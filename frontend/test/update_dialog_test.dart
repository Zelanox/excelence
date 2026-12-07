import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/updates/app_version.dart';
import 'package:frontend/core/updates/update_checker.dart';
import 'package:frontend/core/updates/update_controller.dart';
import 'package:frontend/core/updates/update_offer.dart';
import 'package:frontend/core/updates/update_types.dart';
import 'package:frontend/features/shell/widgets/update_dialog.dart';

/// The update dialog (requirements H2b), driven by a controller with fakes.

UpdateOffer offer({int? minimumBuild}) => UpdateOffer(
      version: '1.2.0',
      build: 7,
      notes: 'Faster sorting',
      file: 'excelence-windows-1.2.0+7.zip',
      size: 10,
      sha256: '0' * 64,
      minimumBuild: minimumBuild,
    );

class Fixture {
  Fixture({
    UpdateCheckResult? check,
    this.download = const UpdateDownloadResult.done('C:/tmp/update.zip'),
    this.installProblem,
  }) : checkResult = check ?? UpdateCheckResult.available(offer()) {
    controller = UpdateController(
      readInstalled: () async => const InstalledVersion(version: '1.0.0', build: 3),
      check: (_) async => checkResult,
      download: (offer, cancel, onProgress) async {
        progress = onProgress;
        cancelled = cancel;
        downloads++;

        if (gate != null) {
          await gate!.future;
        }

        return cancel.isCancelled ? const UpdateDownloadResult.cancelled() : download;
      },
      prepareInstall: () async => null,
      install: (path) async => installProblem,
      quit: () => quits++,
    );
  }

  late final UpdateController controller;
  final UpdateCheckResult checkResult;
  final UpdateDownloadResult download;
  final String? installProblem;
  Completer<void>? gate;
  void Function(int, int)? progress;
  UpdateCancel? cancelled;
  int downloads = 0;
  int quits = 0;
}

Future<void> pumpWith(WidgetTester tester, Fixture fixture, {bool manual = false}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => manual
                ? checkForUpdatesManually(context, fixture.controller)
                : showUpdateDialog(context, fixture.controller),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('an optional update shows its version and notes, and Later closes it', (tester) async {
    final fixture = Fixture();
    await fixture.controller.checkNow();
    await pumpWith(tester, fixture);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('Update available'), findsOneWidget);
    expect(find.textContaining('1.2.0'), findsOneWidget);
    expect(find.text('Faster sorting'), findsOneWidget);
    expect(find.byKey(const ValueKey('update-now')), findsOneWidget);
    expect(find.byKey(const ValueKey('update-later')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('update-later')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('update-dialog')), findsNothing);
    expect(fixture.controller.state, UpdateState.idle);
  });

  testWidgets('a required update cannot be put off: Quit instead of Later, and Back does not close it', (tester) async {
    final fixture = Fixture(check: UpdateCheckResult.available(offer(minimumBuild: 5)));
    await fixture.controller.checkNow();
    await pumpWith(tester, fixture);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('Update required'), findsOneWidget);
    expect(find.byKey(const ValueKey('update-later')), findsNothing);
    expect(find.byKey(const ValueKey('update-quit')), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('update-dialog')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('update-quit')));
    await tester.pump();

    expect(fixture.quits, 1);
  });

  testWidgets('downloading shows progress and Cancel returns to the offer', (tester) async {
    final fixture = Fixture()..gate = Completer<void>();
    await fixture.controller.checkNow();
    await pumpWith(tester, fixture);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('update-now')));
    await tester.pump();

    expect(find.text('Downloading the update'), findsOneWidget);
    expect(find.byKey(const ValueKey('update-cancel')), findsOneWidget);

    fixture.progress!(50, 100);
    await tester.pump();
    expect(find.text('50%'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('update-cancel')));
    fixture.gate!.complete();
    await tester.pumpAndSettle();

    expect(fixture.cancelled!.isCancelled, isTrue);
    expect(find.text('Update available'), findsOneWidget);
    expect(find.byKey(const ValueKey('update-now')), findsOneWidget);
    expect(fixture.quits, 0);

    await tester.tap(find.byKey(const ValueKey('update-later')));
    await tester.pumpAndSettle();
  });

  testWidgets('a successful update closes the app', (tester) async {
    final fixture = Fixture();
    await fixture.controller.checkNow();
    await pumpWith(tester, fixture);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('update-now')));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));

    expect(fixture.quits, 1);
    expect(fixture.downloads, 1);
  });

  testWidgets('a problem shows its message with Try again and Close', (tester) async {
    final fixture = Fixture(installProblem: 'The folder is not writable.');
    await fixture.controller.checkNow();
    await pumpWith(tester, fixture);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('update-now')));
    await tester.pumpAndSettle();

    expect(find.text("The update didn't finish"), findsOneWidget);
    expect(find.text('The folder is not writable.'), findsOneWidget);
    expect(find.byKey(const ValueKey('update-retry')), findsOneWidget);
    expect(fixture.quits, 0);

    await tester.tap(find.byKey(const ValueKey('update-close')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('update-dialog')), findsNothing);
  });

  testWidgets('Check for updates says when the app is up to date', (tester) async {
    final fixture = Fixture(check: const UpdateCheckResult.upToDate());
    await pumpWith(tester, fixture, manual: true);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text("You're up to date"), findsOneWidget);
    expect(find.textContaining('1.0.0'), findsOneWidget);

    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('update-dialog')), findsNothing);
  });

  testWidgets('Check for updates shows a problem with the check', (tester) async {
    final fixture = Fixture(check: const UpdateCheckResult.failed("Can't reach the server."));
    await pumpWith(tester, fixture, manual: true);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text("Can't reach the server."), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('update-close')));
    await tester.pumpAndSettle();
  });
}

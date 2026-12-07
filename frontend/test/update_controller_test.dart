import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/updates/app_version.dart';
import 'package:frontend/core/updates/update_checker.dart';
import 'package:frontend/core/updates/update_controller.dart';
import 'package:frontend/core/updates/update_offer.dart';
import 'package:frontend/core/updates/update_types.dart';

/// Updater phase 2b (requirements H2): what the person sees and can do, with
/// every outside step replaced by a fake.

UpdateOffer offer({int build = 7, int? minimumBuild}) => UpdateOffer(
      version: '1.2.0',
      build: build,
      notes: 'Faster sorting',
      file: 'excelence-windows-1.2.0+7.zip',
      size: 10,
      sha256: '0' * 64,
      minimumBuild: minimumBuild,
    );

class Harness {
  Harness({
    UpdateCheckResult? checkResult,
    this.downloadResult = const UpdateDownloadResult.done('C:/tmp/update.zip'),
    this.prepareProblem,
    this.installProblem,
    this.installedBuild = 3,
    this.versionFails = false,
  }) : checkResult = checkResult ?? UpdateCheckResult.available(offer()) {
    controller = UpdateController(
      readInstalled: () async {
        if (versionFails) {
          throw StateError('no version');
        }

        return InstalledVersion(version: '1.0.0', build: installedBuild);
      },
      check: (build) async {
        calls.add('check:$build');
        return this.checkResult;
      },
      download: (offer, cancel, onProgress) async {
        calls.add('download');
        onProgressSeen = onProgress;
        cancelSeen = cancel;

        if (downloadGate != null) {
          await downloadGate!.future;
        }

        return downloadResult;
      },
      prepareInstall: () async {
        calls.add('prepare');
        return prepareProblem;
      },
      install: (path) async {
        calls.add('install:$path');
        return installProblem;
      },
      quit: () => calls.add('quit'),
    );
  }

  late final UpdateController controller;
  final UpdateCheckResult checkResult;
  final UpdateDownloadResult downloadResult;
  final String? prepareProblem;
  final String? installProblem;
  final int installedBuild;
  final bool versionFails;

  final List<String> calls = [];
  Completer<void>? downloadGate;
  void Function(int, int)? onProgressSeen;
  UpdateCancel? cancelSeen;
}

void main() {
  group('checking', () {
    test('a newer build becomes an offer, with required worked out from the build', () async {
      final plain = Harness();
      await plain.controller.checkNow();

      expect(plain.controller.state, UpdateState.available);
      expect(plain.controller.offer!.build, 7);
      expect(plain.controller.isRequired, isFalse);
      expect(plain.controller.installedVersion, '1.0.0');
      expect(plain.calls, ['check:3']);

      final required = Harness(
        checkResult: UpdateCheckResult.available(offer(minimumBuild: 5)),
      );
      await required.controller.checkNow();

      expect(required.controller.isRequired, isTrue);
    });

    test('a manual check always reports its result', () async {
      final upToDate = Harness(checkResult: const UpdateCheckResult.upToDate());
      final none = Harness(checkResult: const UpdateCheckResult.noneOffered());
      final failed = Harness(checkResult: const UpdateCheckResult.failed('No connection.'));

      await upToDate.controller.checkNow();
      await none.controller.checkNow();
      await failed.controller.checkNow();

      expect(upToDate.controller.state, UpdateState.upToDate);
      expect(none.controller.state, UpdateState.upToDate);
      expect(none.controller.message, contains('No update has been published'));
      expect(failed.controller.state, UpdateState.failed);
      expect(failed.controller.message, 'No connection.');
    });

    test('the quiet check only speaks when there is an update', () async {
      final upToDate = Harness(checkResult: const UpdateCheckResult.upToDate());
      final none = Harness(checkResult: const UpdateCheckResult.noneOffered());
      final failed = Harness(checkResult: const UpdateCheckResult.failed('No connection.'));
      final available = Harness();

      for (final harness in [upToDate, none, failed]) {
        await harness.controller.checkNow(quiet: true);
        expect(harness.controller.state, UpdateState.idle);
      }

      await available.controller.checkNow(quiet: true);
      expect(available.controller.state, UpdateState.available);
    });

    test('not knowing its own version is a failure for a manual check and silent for a quiet one', () async {
      final manual = Harness(versionFails: true);
      final quiet = Harness(versionFails: true);

      await manual.controller.checkNow();
      await quiet.controller.checkNow(quiet: true);

      expect(manual.controller.state, UpdateState.failed);
      expect(quiet.controller.state, UpdateState.idle);
      expect(manual.calls, isEmpty);
    });

    test('a second check while one is running does nothing', () async {
      final harness = Harness();
      final first = harness.controller.checkNow();
      final second = harness.controller.checkNow();

      await Future.wait([first, second]);

      expect(harness.calls.where((c) => c.startsWith('check')).length, 1);
    });
  });

  group('updating', () {
    test('download, then save, then install, then close - in that order', () async {
      final harness = Harness();
      await harness.controller.checkNow();
      final states = <UpdateState>[];
      harness.controller.addListener(() => states.add(harness.controller.state));

      await harness.controller.startUpdate();

      expect(harness.calls, [
        'check:3',
        'download',
        'prepare',
        'install:C:/tmp/update.zip',
        'quit',
      ]);
      expect(states.first, UpdateState.downloading);
      expect(states, contains(UpdateState.installing));
    });

    test('progress is reported as a fraction', () async {
      final harness = Harness()..downloadGate = Completer<void>();
      await harness.controller.checkNow();

      final running = harness.controller.startUpdate();
      await Future<void>.delayed(Duration.zero);

      expect(harness.controller.state, UpdateState.downloading);
      expect(harness.controller.progress, isNull);

      harness.onProgressSeen!(50, 100);
      expect(harness.controller.progress, 0.5);

      harness.downloadGate!.complete();
      await running;
    });

    test('a failed download shows the reason and installs nothing', () async {
      final harness = Harness(
        downloadResult: const UpdateDownloadResult.failed('The download was damaged.'),
      );
      await harness.controller.checkNow();
      await harness.controller.startUpdate();

      expect(harness.controller.state, UpdateState.failed);
      expect(harness.controller.message, 'The download was damaged.');
      expect(harness.calls, ['check:3', 'download']);
    });

    test('cancel returns to the offer and the update can be started again', () async {
      final harness = Harness(downloadResult: const UpdateDownloadResult.cancelled())
        ..downloadGate = Completer<void>();
      await harness.controller.checkNow();

      final running = harness.controller.startUpdate();
      await Future<void>.delayed(Duration.zero);
      harness.controller.cancelDownload();

      expect(harness.cancelSeen!.isCancelled, isTrue);

      harness.downloadGate!.complete();
      await running;

      expect(harness.controller.state, UpdateState.available);
      expect(harness.controller.offer, isNotNull);
      expect(harness.calls, ['check:3', 'download']);

      harness.downloadGate = null;
      await harness.controller.startUpdate();
      expect(harness.calls.where((c) => c == 'download').length, 2);
    });

    test('work that cannot be saved stops the update before it starts', () async {
      final harness = Harness(prepareProblem: 'Your changes could not be saved.');
      await harness.controller.checkNow();
      await harness.controller.startUpdate();

      expect(harness.controller.state, UpdateState.failed);
      expect(harness.controller.message, 'Your changes could not be saved.');
      expect(harness.calls.any((c) => c.startsWith('install')), isFalse);
      expect(harness.calls.contains('quit'), isFalse);
    });

    test('an updater that cannot start keeps the app open and says why', () async {
      final harness = Harness(installProblem: 'The folder is not writable.');
      await harness.controller.checkNow();
      await harness.controller.startUpdate();

      expect(harness.controller.state, UpdateState.failed);
      expect(harness.controller.message, 'The folder is not writable.');
      expect(harness.calls.contains('quit'), isFalse);
    });

    test('starting twice while it runs downloads once', () async {
      final harness = Harness()..downloadGate = Completer<void>();
      await harness.controller.checkNow();

      final first = harness.controller.startUpdate();
      await Future<void>.delayed(Duration.zero);
      final second = harness.controller.startUpdate();

      harness.downloadGate!.complete();
      await Future.wait([first, second]);

      expect(harness.calls.where((c) => c == 'download').length, 1);
    });

    test('there is nothing to start without an offer', () async {
      final harness = Harness();
      await harness.controller.startUpdate();

      expect(harness.calls, isEmpty);
      expect(harness.controller.state, UpdateState.idle);
    });

    test('try again repeats the download when there is an offer, the check when there is none', () async {
      final withOffer = Harness(
        downloadResult: const UpdateDownloadResult.failed('Try later.'),
      );
      await withOffer.controller.checkNow();
      await withOffer.controller.startUpdate();
      await withOffer.controller.retry();

      expect(withOffer.calls.where((c) => c == 'download').length, 2);

      final noOffer = Harness(checkResult: const UpdateCheckResult.failed('No connection.'));
      await noOffer.controller.checkNow();
      await noOffer.controller.retry();

      expect(noOffer.calls.where((c) => c.startsWith('check')).length, 2);
    });

    test('dismiss forgets the message, but not while something is running', () async {
      final harness = Harness()..downloadGate = Completer<void>();
      await harness.controller.checkNow();

      final running = harness.controller.startUpdate();
      await Future<void>.delayed(Duration.zero);
      harness.controller.dismiss();

      expect(harness.controller.state, UpdateState.downloading);

      harness.downloadGate!.complete();
      await running;
    });
  });
}

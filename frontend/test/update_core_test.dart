import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/core/api/api_client.dart';
import 'package:frontend/core/updates/update_checker.dart';
import 'package:frontend/core/updates/update_downloader.dart';
import 'package:frontend/core/updates/update_offer.dart';

/// Updater phase 2a (requirements H2): reading the server's offer, deciding
/// whether it is newer or required, and downloading it safely. No real
/// server; the HTTP client is replaced.

final List<int> package = List<int>.generate(5000, (i) => i % 251);
final String packageSha = sha256.convert(package).toString();

Map<String, Object?> entry({
  String version = '1.2.0',
  int build = 7,
  int? minimumBuild,
  String? sha,
  int? size,
  String file = 'excelence-windows-1.2.0+7.zip',
}) =>
    {
      'version': version,
      'build': build,
      'notes': 'Faster sorting',
      'file': file,
      'size': size ?? package.length,
      'sha256': sha ?? packageSha,
      'minimum_build': minimumBuild,
      'published_at': '2026-12-05T10:00:00+00:00',
    };

Map<String, Object?> manifest(Map<String, Object?> windows) => {
      'schema': 1,
      'platforms': {'windows': windows},
    };

http.Response json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json'},
    );

Future<UpdateCheckResult> runCheck(
  http.Response Function(http.Request request) answer, {
  int currentBuild = 3,
  String? platform = 'windows',
}) {
  final checker = UpdateChecker(
    api: ApiClient(baseUrl: 'http://server:8000/', accessToken: 'secret'),
    platform: platform,
    currentBuild: currentBuild,
    timeout: const Duration(milliseconds: 300),
  );

  return http.runWithClient(
    () => checker.check(),
    () => MockClient((request) async => answer(request)),
  );
}

UpdateOffer offer({int? minimumBuild, String? sha, int? size}) =>
    offerFromManifest(
      manifest(entry(minimumBuild: minimumBuild, sha: sha, size: size)),
      'windows',
    )!;

void main() {
  group('reading the manifest', () {
    test('a full entry becomes an offer', () {
      final result = offer(minimumBuild: 5);

      expect(result.version, '1.2.0');
      expect(result.build, 7);
      expect(result.notes, 'Faster sorting');
      expect(result.file, 'excelence-windows-1.2.0+7.zip');
      expect(result.size, package.length);
      expect(result.minimumBuild, 5);
    });

    test('no entry for the platform means no offer', () {
      expect(offerFromManifest(manifest(entry()), 'android'), isNull);
      expect(offerFromManifest({'schema': 1, 'platforms': {}}, 'windows'), isNull);
    });

    test('damaged manifests and entries are rejected, never half-used', () {
      final bad = <Object?>[
        null,
        'text',
        <Object?>[],
        {'schema': 1},
        {'platforms': []},
        manifest(entry(file: '../x.zip')),
        manifest(entry(file: 'a..zip')),
        manifest(entry(file: '')),
        manifest(entry(file: r'..\x.zip')),
        manifest(entry(sha: 'xyz')),
        manifest(entry(sha: 'A' * 64)),
        manifest(entry(size: 0)),
        manifest(entry(build: 0)),
        manifest(entry(version: '1.2')),
        manifest(entry(minimumBuild: 9)),
        manifest({...entry(), 'notes': 5}),
        manifest({...entry(), 'size': '5'}),
        {'platforms': {'windows': 'x'}},
      ];

      for (final value in bad) {
        expect(
          () => offerFromManifest(value, 'windows'),
          throwsFormatException,
          reason: '$value',
        );
      }
    });

    test('newer and required are decided by the build number only', () {
      final optional = offer();
      final required = offer(minimumBuild: 5);

      expect(optional.isNewerThan(6), isTrue);
      expect(optional.isNewerThan(7), isFalse);
      expect(optional.isNewerThan(8), isFalse);

      expect(optional.isRequiredFor(1), isFalse);
      expect(required.isRequiredFor(4), isTrue);
      expect(required.isRequiredFor(5), isFalse);
      expect(required.isRequiredFor(6), isFalse);
    });
  });

  group('checking', () {
    test('a newer build is offered, and the request carries the token', () async {
      http.Request? seen;
      final result = await runCheck((request) {
        seen = request;
        return json(manifest(entry()));
      });

      expect(result.status, UpdateCheckStatus.available);
      expect(result.offer!.build, 7);
      expect(seen!.url.path, '/updates/manifest');
      expect(seen!.headers['Authorization'], 'Bearer secret');
    });

    test('an equal or older build is up to date, never offered', () async {
      for (final current in [7, 8, 100]) {
        final result = await runCheck(
          (_) => json(manifest(entry())),
          currentBuild: current,
        );

        expect(result.status, UpdateCheckStatus.upToDate, reason: '$current');
      }
    });

    test('nothing for this platform, or nothing published, offers nothing', () async {
      expect(
        (await runCheck((_) => json(manifest(entry())), platform: 'android')).status,
        UpdateCheckStatus.noneOffered,
      );
      expect(
        (await runCheck((_) => json({'detail': 'No update has been published.'}, 404))).status,
        UpdateCheckStatus.noneOffered,
      );
      expect(
        (await runCheck((_) => json(manifest(entry())), platform: null)).status,
        UpdateCheckStatus.noneOffered,
      );
    });

    test('problems become friendly messages, never raw errors', () async {
      final cases = <int, String>{
        401: 'access token',
        503: 'damaged',
        500: 'Could not check',
      };

      for (final entryCase in cases.entries) {
        final result = await runCheck(
          (_) => json({'detail': 'Traceback boom'}, entryCase.key),
        );

        expect(result.status, UpdateCheckStatus.failed);
        expect(result.message, contains(entryCase.value));
        expect(result.message, isNot(contains('Traceback')));
      }
    });

    test('unreadable and damaged answers fail with a message', () async {
      final notJson = await runCheck((_) => http.Response('not json', 200));
      final damaged = await runCheck(
        (_) => json(manifest(entry(file: '../x.zip'))),
      );

      expect(notJson.status, UpdateCheckStatus.failed);
      expect(damaged.status, UpdateCheckStatus.failed);
      expect(notJson.message, isNot(contains('FormatException')));
    });

    test('no connection and a slow server fail with the connection message', () async {
      final refused = UpdateChecker(
        api: ApiClient(baseUrl: 'http://server:8000'),
        platform: 'windows',
        currentBuild: 1,
      );
      final noConnection = await http.runWithClient(
        () => refused.check(),
        () => MockClient((_) async => throw http.ClientException('Connection refused')),
      );
      final slow = await http.runWithClient(
        () => UpdateChecker(
          api: ApiClient(baseUrl: 'http://server:8000'),
          platform: 'windows',
          currentBuild: 1,
          timeout: const Duration(milliseconds: 50),
        ).check(),
        () => MockClient((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 400));
          return json(manifest(entry()));
        }),
      );

      expect(noConnection.status, UpdateCheckStatus.failed);
      expect(noConnection.message, contains("Can't reach the server"));
      expect(slow.status, UpdateCheckStatus.failed);
      expect(slow.message, contains("Can't reach the server"));
    });
  });

  group('downloading', () {
    late Directory folder;

    setUp(() => folder = Directory.systemTemp.createTempSync('excelence_update_test'));
    tearDown(() {
      if (folder.existsSync()) {
        folder.deleteSync(recursive: true);
      }
    });

    Future<UpdateDownloadResult> download(
      http.StreamedResponse Function(http.BaseRequest request) answer, {
      UpdateOffer? wanted,
      UpdateCancel? cancel,
      void Function(int, int)? onProgress,
      Directory? into,
    }) {
      return http.runWithClient(
        () => downloadUpdate(
          api: ApiClient(baseUrl: 'http://server:8000', accessToken: 'secret'),
          offer: wanted ?? offer(),
          folder: into ?? folder,
          cancel: cancel,
          onProgress: onProgress,
        ),
        () => MockClient.streaming((request, _) async => answer(request)),
      );
    }

    http.StreamedResponse chunks(List<List<int>> parts, [int status = 200]) =>
        http.StreamedResponse(Stream.fromIterable(parts), status);

    List<List<int>> split(List<int> bytes, int size) => [
          for (var i = 0; i < bytes.length; i += size)
            bytes.sublist(i, i + size > bytes.length ? bytes.length : i + size),
        ];

    List<String> names() =>
        folder.listSync().map((e) => e.uri.pathSegments.last).toList()..sort();

    test('a good download is verified, named properly, and reports progress', () async {
      http.BaseRequest? seen;
      final progress = <int>[];

      final result = await download(
        (request) {
          seen = request;
          return chunks(split(package, 1000));
        },
        onProgress: (received, total) {
          expect(total, package.length);
          progress.add(received);
        },
      );

      expect(result.status, UpdateDownloadStatus.done);
      expect(await File(result.path!).readAsBytes(), package);
      expect(names(), ['excelence-windows-1.2.0+7.zip']);
      expect(seen!.url.path, '/updates/files/excelence-windows-1.2.0%2B7.zip');
      expect(seen!.headers['Authorization'], 'Bearer secret');
      expect(progress, [1000, 2000, 3000, 4000, 5000]);
    });

    test('a tampered file is refused and leaves nothing behind', () async {
      final tampered = [...package]..[100] = (package[100] + 1) % 256;
      final result = await download((_) => chunks(split(tampered, 1000)));

      expect(result.status, UpdateDownloadStatus.failed);
      expect(result.message, contains('damaged'));
      expect(names(), isEmpty);
    });

    test('a short or too-long file is refused and leaves nothing behind', () async {
      final shorter = await download((_) => chunks(split(package.sublist(0, 4000), 1000)));
      final longer = await download((_) => chunks(split([...package, 1, 2, 3], 1000)));

      expect(shorter.status, UpdateDownloadStatus.failed);
      expect(longer.status, UpdateDownloadStatus.failed);
      expect(names(), isEmpty);
    });

    test('cancel stops the download and removes the partial file', () async {
      final cancel = UpdateCancel();
      final result = await download(
        (_) => chunks(split(package, 1000)),
        cancel: cancel,
        onProgress: (received, _) {
          if (received >= 2000) cancel.cancel();
        },
      );

      expect(result.status, UpdateDownloadStatus.cancelled);
      expect(names(), isEmpty);
    });

    test('cancelled before it starts downloads nothing usable', () async {
      final cancel = UpdateCancel()..cancel();
      final result = await download((_) => chunks(split(package, 1000)), cancel: cancel);

      expect(result.status, UpdateDownloadStatus.cancelled);
      expect(names(), isEmpty);
    });

    test('server answers become friendly messages and leave nothing behind', () async {
      final cases = <int, String>{
        404: 'no longer has',
        401: 'access token',
        500: 'could not send',
      };

      for (final entryCase in cases.entries) {
        final result = await download((_) => chunks([utf8.encode('Traceback')], entryCase.key));

        expect(result.status, UpdateDownloadStatus.failed);
        expect(result.message, contains(entryCase.value));
        expect(result.message, isNot(contains('Traceback')));
        expect(names(), isEmpty);
      }
    });

    test('a connection that drops half-way fails cleanly', () async {
      final controller = StreamController<List<int>>();
      final future = download(
        (_) => http.StreamedResponse(controller.stream, 200),
      );

      controller.add(package.sublist(0, 1500));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      controller.addError(http.ClientException('Connection reset'));
      await controller.close();

      final result = await future;

      expect(result.status, UpdateDownloadStatus.failed);
      expect(result.message, contains("Can't reach the server"));
      expect(names(), isEmpty);
    });

    test('no connection at all fails with the connection message', () async {
      final result = await http.runWithClient(
        () => downloadUpdate(
          api: ApiClient(baseUrl: 'http://server:8000'),
          offer: offer(),
          folder: folder,
        ),
        () => MockClient.streaming((_, _) async => throw http.ClientException('refused')),
      );

      expect(result.status, UpdateDownloadStatus.failed);
      expect(result.message, contains("Can't reach the server"));
      expect(names(), isEmpty);
    });

    test('a folder that cannot be used gives the disk message', () async {
      final blocker = File('${folder.path}${Platform.pathSeparator}blocker')..writeAsStringSync('x');
      final result = await download(
        (_) => chunks(split(package, 1000)),
        into: Directory('${blocker.path}${Platform.pathSeparator}inside'),
      );

      expect(result.status, UpdateDownloadStatus.failed);
      expect(result.message, contains('free space'));
    });

    test('an earlier partial file or copy is replaced', () async {
      File('${folder.path}${Platform.pathSeparator}excelence-windows-1.2.0+7.zip.part')
          .writeAsBytesSync([9, 9, 9]);
      File('${folder.path}${Platform.pathSeparator}excelence-windows-1.2.0+7.zip')
          .writeAsBytesSync([8, 8, 8]);

      final result = await download((_) => chunks(split(package, 1000)));

      expect(result.status, UpdateDownloadStatus.done);
      expect(await File(result.path!).readAsBytes(), package);
      expect(names(), ['excelence-windows-1.2.0+7.zip']);
    });

    test('downloading twice in a row works', () async {
      final first = await download((_) => chunks(split(package, 1000)));
      final second = await download((_) => chunks(split(package, 700)));

      expect(first.status, UpdateDownloadStatus.done);
      expect(second.status, UpdateDownloadStatus.done);
      expect(names(), ['excelence-windows-1.2.0+7.zip']);
    });
  });
}

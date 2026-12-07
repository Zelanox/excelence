import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/updates/windows_installer.dart';

/// Starting the Windows updater (requirements H2c). The script itself is
/// checked by hand on Windows; here: its command line, where it is written,
/// and the refusals.

void main() {
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('excelence_installer_test'));
  tearDown(() {
    if (root.existsSync()) {
      root.deleteSync(recursive: true);
    }
  });

  String path(String a, [String? b]) =>
      [a, if (b != null) b].join(Platform.pathSeparator);

  test('the command line carries everything the script needs', () {
    expect(
      installerArguments(
        script: r'C:\t\apply_update.ps1',
        processId: 42,
        zip: r'C:\t\u.zip',
        installDir: r'E:\app\Release',
        exeName: 'frontend.exe',
        log: r'E:\app\Release.update.log',
      ),
      [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-WindowStyle',
        'Hidden',
        '-File',
        r'C:\t\apply_update.ps1',
        '-ProcessId',
        '42',
        '-Zip',
        r'C:\t\u.zip',
        '-InstallDir',
        r'E:\app\Release',
        '-ExeName',
        'frontend.exe',
        '-Log',
        r'E:\app\Release.update.log',
      ],
    );
  });

  test('the script waits, unpacks, swaps with a way back, and restarts the app', () {
    for (final part in [
      'Get-Process -Id \$ProcessId',
      'Expand-Archive',
      "'.old'",
      'Move-Item -LiteralPath \$InstallDir -Destination \$old',
      'The old version was put back.',
      'Start-Process',
      'does not contain',
    ]) {
      expect(updateScript, contains(part), reason: part);
    }
  });

  test('a writable folder gets the script (with a byte-order mark) and the updater is started', () async {
    final appDir = Directory(path(root.path, 'Release'))..createSync();
    final zip = File(path(root.path, 'u.zip'))..writeAsBytesSync([1, 2, 3]);
    String? executable;
    List<String>? arguments;

    final result = await startWindowsInstall(
      zip: zip,
      executable: path(appDir.path, 'frontend.exe'),
      processId: 99,
      scriptFolder: Directory(path(root.path, 'scripts')),
      start: (exe, args) async {
        executable = exe;
        arguments = args;
      },
    );

    expect(result, isNull);
    expect(executable, 'powershell.exe');

    final script = File(path(path(root.path, 'scripts'), updateScriptName));
    expect(script.existsSync(), isTrue);
    expect(script.readAsBytesSync().take(3).toList(), [0xEF, 0xBB, 0xBF]);

    expect(arguments, contains(script.path));
    expect(arguments![arguments!.indexOf('-ProcessId') + 1], '99');
    expect(arguments![arguments!.indexOf('-Zip') + 1], zip.path);
    expect(arguments![arguments!.indexOf('-InstallDir') + 1], appDir.path);
    expect(arguments![arguments!.indexOf('-ExeName') + 1], 'frontend.exe');
    expect(arguments![arguments!.indexOf('-Log') + 1], path(root.path, 'Release.update.log'));
    expect(File(path(root.path, '.excelence_write_test')).existsSync(), isFalse);
  });

  test('a folder that cannot be written is refused with the download location and nothing is started', () async {
    final zip = File(path(root.path, 'u.zip'))..writeAsBytesSync([1]);
    var started = false;

    final result = await startWindowsInstall(
      zip: zip,
      executable: path(path(root.path, 'missing'), path('Release', 'frontend.exe')),
      scriptFolder: Directory(path(root.path, 'scripts')),
      start: (_, _) async => started = true,
    );

    expect(result, contains('not writable'));
    expect(result, contains(zip.path));
    expect(started, isFalse);
  });

  test('an updater that cannot be started is reported, never thrown', () async {
    final appDir = Directory(path(root.path, 'Release'))..createSync();
    final zip = File(path(root.path, 'u.zip'))..writeAsBytesSync([1]);

    final result = await startWindowsInstall(
      zip: zip,
      executable: path(appDir.path, 'frontend.exe'),
      scriptFolder: Directory(path(root.path, 'scripts')),
      start: (_, _) async => throw const ProcessException('powershell.exe', []),
    );

    expect(result, contains('Could not start the updater'));
    expect(result, contains(zip.path));
  });
}

import 'dart:convert';
import 'dart:io';

/// Replaces the running Windows app with a downloaded, verified update
/// (requirements H2c).
///
/// A running program cannot overwrite itself, so a small PowerShell script
/// does it after the app has closed: it waits for the app to exit, unpacks
/// the zip next to the app, moves the old app folder aside, moves the new one
/// in, and starts it. If anything goes wrong it puts the old folder back and
/// starts the old app again, so the person is never left without one. The old
/// folder is kept as `<folder>.old` until the next update, and what happened
/// is written to `<folder>.update.log`.
///
/// It needs a normal folder the person can write to (not Program Files).
const String updateScriptName = 'apply_update.ps1';

const String updateScript = r'''
param(
  [Parameter(Mandatory = $true)][int]$ProcessId,
  [Parameter(Mandatory = $true)][string]$Zip,
  [Parameter(Mandatory = $true)][string]$InstallDir,
  [Parameter(Mandatory = $true)][string]$ExeName,
  [Parameter(Mandatory = $true)][string]$Log
)

$ErrorActionPreference = 'Stop'

function Write-Log([string]$Text) {
  try { Add-Content -LiteralPath $Log -Value ('{0} {1}' -f (Get-Date -Format 's'), $Text) } catch { }
}

$InstallDir = $InstallDir.TrimEnd('\')
$parent = Split-Path -Parent $InstallDir
$leaf = Split-Path -Leaf $InstallDir
$stage = Join-Path $parent ($leaf + '.new')
$old = Join-Path $parent ($leaf + '.old')
$done = $false

try {
  Write-Log "Updating $InstallDir from $Zip"

  $deadline = (Get-Date).AddSeconds(60)
  while ((Get-Process -Id $ProcessId -ErrorAction SilentlyContinue) -and ((Get-Date) -lt $deadline)) {
    Start-Sleep -Milliseconds 300
  }
  if (Get-Process -Id $ProcessId -ErrorAction SilentlyContinue) {
    throw 'The app did not close in time.'
  }

  if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
  if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Recurse -Force }

  Expand-Archive -LiteralPath $Zip -DestinationPath $stage -Force

  $root = $stage
  if (-not (Test-Path -LiteralPath (Join-Path $root $ExeName))) {
    $folders = @(Get-ChildItem -LiteralPath $stage -Directory)
    $files = @(Get-ChildItem -LiteralPath $stage -File)
    if ($folders.Count -eq 1 -and $files.Count -eq 0) { $root = $folders[0].FullName }
  }
  if (-not (Test-Path -LiteralPath (Join-Path $root $ExeName))) {
    throw "The update does not contain $ExeName."
  }

  Move-Item -LiteralPath $InstallDir -Destination $old
  try {
    Move-Item -LiteralPath $root -Destination $InstallDir
  } catch {
    Move-Item -LiteralPath $old -Destination $InstallDir
    throw
  }

  $done = $true
  Write-Log 'The new version is in place.'
} catch {
  Write-Log ('FAILED: ' + $_.Exception.Message)
  if ((-not (Test-Path -LiteralPath $InstallDir)) -and (Test-Path -LiteralPath $old)) {
    try { Move-Item -LiteralPath $old -Destination $InstallDir; Write-Log 'The old version was put back.' } catch { Write-Log ('Could not put the old version back: ' + $_.Exception.Message) }
  }
}

try {
  if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
  if ($done) { Remove-Item -LiteralPath $Zip -Force -ErrorAction SilentlyContinue }
} catch { }

try {
  Start-Process -FilePath (Join-Path $InstallDir $ExeName) -WorkingDirectory $InstallDir
  Write-Log 'The app was started.'
} catch {
  Write-Log ('Could not start the app: ' + $_.Exception.Message)
}
''';

/// The command line for PowerShell. Kept as a plain function so a test can
/// check it without starting anything.
List<String> installerArguments({
  required String script,
  required int processId,
  required String zip,
  required String installDir,
  required String exeName,
  required String log,
}) {
  return [
    '-NoProfile',
    '-ExecutionPolicy',
    'Bypass',
    '-WindowStyle',
    'Hidden',
    '-File',
    script,
    '-ProcessId',
    '$processId',
    '-Zip',
    zip,
    '-InstallDir',
    installDir,
    '-ExeName',
    exeName,
    '-Log',
    log,
  ];
}

typedef ProcessStarter = Future<void> Function(
  String executable,
  List<String> arguments,
);

Future<void> _startDetached(String executable, List<String> arguments) async {
  await Process.start(
    executable,
    arguments,
    mode: ProcessStartMode.detached,
  );
}

/// Starts the updater for the verified zip at [zip]. Returns null when it
/// started (the app should now close), or a message for the person.
///
/// The parameters after [zip] exist for tests.
Future<String?> startWindowsInstall({
  required File zip,
  String? executable,
  int? processId,
  ProcessStarter? start,
  Directory? scriptFolder,
}) async {
  final exe = File(executable ?? Platform.resolvedExecutable);
  final installDir = exe.parent;
  final parent = installDir.parent;

  final problem =
      'Excelence cannot replace itself in ${installDir.path} because that '
      'folder is not writable. The update was downloaded to ${zip.path}. '
      'Unzip it over the app yourself, or move the app to a normal folder.';

  try {
    final probe = File(
      '${parent.path}${Platform.pathSeparator}.excelence_write_test',
    );
    await probe.writeAsString('test');
    await probe.delete();
  } catch (_) {
    return problem;
  }

  try {
    final folder = scriptFolder ??
        Directory(
          '${Directory.systemTemp.path}${Platform.pathSeparator}excelence_update',
        );
    await folder.create(recursive: true);

    final script = File('${folder.path}${Platform.pathSeparator}$updateScriptName');
    // A byte-order mark so Windows PowerShell reads any non-ASCII path right.
    await script.writeAsBytes([0xEF, 0xBB, 0xBF, ...utf8.encode(updateScript)]);

    final name = installDir.uri.pathSegments.where((s) => s.isNotEmpty).last;
    final log = '${parent.path}${Platform.pathSeparator}$name.update.log';

    await (start ?? _startDetached)(
      'powershell.exe',
      installerArguments(
        script: script.path,
        processId: processId ?? pid,
        zip: zip.path,
        installDir: installDir.path,
        exeName: exe.uri.pathSegments.last,
        log: log,
      ),
    );

    return null;
  } catch (error) {
    stderr.writeln('[WindowsInstaller] $error');
    return 'Could not start the updater. The update was downloaded to ${zip.path}.';
  }
}

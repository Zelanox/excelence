import 'dart:io';

import '../api/api_client.dart';
import 'update_downloader.dart';
import 'update_offer.dart';
import 'update_types.dart';
import 'windows_installer.dart';

/// Only Windows can install an update by itself so far (Android: phase 3).
bool get updateInstallSupported => Platform.isWindows;

Future<UpdateDownloadResult> downloadUpdatePackage({
  required ApiClient api,
  required UpdateOffer offer,
  UpdateCancel? cancel,
  void Function(int received, int total)? onProgress,
}) async {
  final folder = Directory(
    '${Directory.systemTemp.path}${Platform.pathSeparator}excelence_update',
  );

  // Packages left by an earlier try are not wanted any more.
  try {
    if (await folder.exists()) {
      await for (final item in folder.list()) {
        if (item is File && !item.path.endsWith('.ps1')) {
          await item.delete();
        }
      }
    }
  } catch (_) {
    // Whatever cannot be removed is replaced or ignored.
  }

  return downloadUpdate(
    api: api,
    offer: offer,
    folder: folder,
    cancel: cancel,
    onProgress: onProgress,
  );
}

Future<String?> startInstall(String packagePath) {
  return startWindowsInstall(zip: File(packagePath));
}

void quitApp() => exit(0);

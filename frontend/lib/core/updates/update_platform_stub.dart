import '../api/api_client.dart';
import 'update_offer.dart';
import 'update_types.dart';

const String _unsupported = 'Updating is not available on this device.';

/// Whether this device can install an update by itself.
bool get updateInstallSupported => false;

Future<UpdateDownloadResult> downloadUpdatePackage({
  required ApiClient api,
  required UpdateOffer offer,
  UpdateCancel? cancel,
  void Function(int received, int total)? onProgress,
}) async {
  return const UpdateDownloadResult.failed(_unsupported);
}

/// Starts the updater; null when it started, otherwise a message.
Future<String?> startInstall(String packagePath) async => _unsupported;

/// Closes the app.
void quitApp() {}

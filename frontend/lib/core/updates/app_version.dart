import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// Which kind of device this is, as the server names it: "windows" or
/// "android". Null anywhere else (web, macOS, ...): such a device is never
/// offered an update.
String? currentUpdatePlatform() {
  if (kIsWeb) {
    return null;
  }

  switch (defaultTargetPlatform) {
    case TargetPlatform.windows:
      return 'windows';
    case TargetPlatform.android:
      return 'android';
    default:
      return null;
  }
}

/// The version of the app that is running, read from the build
/// (`version: 1.2.0+7` in pubspec.yaml, or --build-name / --build-number).
class InstalledVersion {
  const InstalledVersion({required this.version, required this.build});

  final String version;

  /// 0 when the build did not say (then every published build is newer).
  final int build;

  static Future<InstalledVersion> read() async {
    final info = await PackageInfo.fromPlatform();

    return InstalledVersion(
      version: info.version,
      build: int.tryParse(info.buildNumber) ?? 0,
    );
  }
}

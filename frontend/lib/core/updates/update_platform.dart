/// What differs between a device that can install updates and one that
/// cannot (the web, or a platform whose installer is not built yet). The
/// right file is chosen at build time, so web builds never see dart:io.
export 'update_platform_stub.dart'
    if (dart.library.io) 'update_platform_io.dart';

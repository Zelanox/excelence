/// One update the server offers for this kind of device (requirements H).
///
/// Built from the server's manifest. Every field is checked, so a damaged
/// manifest is reported instead of half-used: the app never downloads from a
/// name or compares against a number it could not trust.
class UpdateOffer {
  const UpdateOffer({
    required this.version,
    required this.build,
    required this.notes,
    required this.file,
    required this.size,
    required this.sha256,
    required this.minimumBuild,
  });

  /// Shown to the person, e.g. "1.2.0".
  final String version;

  /// The number that is compared: an app is out of date when its own build
  /// is lower than this.
  final int build;

  final String notes;

  /// Name of the package on the server.
  final String file;

  /// Exact size in bytes; what arrives must match.
  final int size;

  /// Lower-case hex SHA-256 of the package; what arrives must match.
  final String sha256;

  /// An app whose build is below this must update. Null: the update is
  /// optional.
  final int? minimumBuild;

  /// Whether this build of the app must update before it can be used.
  bool isRequiredFor(int currentBuild) {
    final minimum = minimumBuild;

    return minimum != null && currentBuild < minimum;
  }

  /// Whether this offer is newer than the app. An equal or lower build is
  /// never offered (no downgrades, no reinstalling the same build).
  bool isNewerThan(int currentBuild) => build > currentBuild;
}

final RegExp _versionPattern = RegExp(r'^\d{1,4}\.\d{1,4}\.\d{1,4}$');
final RegExp _fileNamePattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._+-]*$');
final RegExp _shaPattern = RegExp(r'^[0-9a-f]{64}$');

/// The offer for [platform] ("windows" or "android") in the decoded manifest,
/// or null when the server has nothing for it.
///
/// Throws [FormatException] when the manifest, or the entry for [platform],
/// is not in the expected shape.
UpdateOffer? offerFromManifest(Object? manifest, String platform) {
  const damaged = 'The update information from the server is not valid.';

  if (manifest is! Map) {
    throw const FormatException(damaged);
  }

  final platforms = manifest['platforms'];

  if (platforms is! Map) {
    throw const FormatException(damaged);
  }

  final entry = platforms[platform];

  if (entry == null) {
    return null;
  }

  if (entry is! Map) {
    throw const FormatException(damaged);
  }

  final version = entry['version'];
  final build = entry['build'];
  final file = entry['file'];
  final size = entry['size'];
  final sha = entry['sha256'];
  final minimum = entry['minimum_build'];
  final notes = entry['notes'] ?? '';

  final valid = version is String &&
      _versionPattern.hasMatch(version) &&
      build is int &&
      build >= 1 &&
      file is String &&
      _fileNamePattern.hasMatch(file) &&
      !file.contains('..') &&
      size is int &&
      size > 0 &&
      sha is String &&
      _shaPattern.hasMatch(sha) &&
      (minimum == null || (minimum is int && minimum >= 1 && minimum <= build)) &&
      notes is String;

  if (!valid) {
    throw const FormatException(damaged);
  }

  return UpdateOffer(
    version: version,
    build: build,
    notes: notes,
    file: file,
    size: size,
    sha256: sha,
    minimumBuild: minimum as int?,
  );
}

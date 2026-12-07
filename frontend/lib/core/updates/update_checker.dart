import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../api/api_client.dart';
import '../api/endpoints.dart';
import 'update_offer.dart';

enum UpdateCheckStatus {
  /// The server offers a newer build; see [UpdateCheckResult.offer].
  available,

  /// The server's build is not newer than this app's.
  upToDate,

  /// The server has no update for this kind of device (or none at all).
  noneOffered,

  /// The check itself did not work; see [UpdateCheckResult.message].
  failed,
}

class UpdateCheckResult {
  const UpdateCheckResult._(this.status, {this.offer, this.message = ''});

  const UpdateCheckResult.available(UpdateOffer offer)
      : this._(UpdateCheckStatus.available, offer: offer);

  const UpdateCheckResult.upToDate()
      : this._(UpdateCheckStatus.upToDate);

  const UpdateCheckResult.noneOffered()
      : this._(UpdateCheckStatus.noneOffered);

  const UpdateCheckResult.failed(String message)
      : this._(UpdateCheckStatus.failed, message: message);

  final UpdateCheckStatus status;
  final UpdateOffer? offer;

  /// For [UpdateCheckStatus.failed]: one sentence for the person.
  final String message;
}

/// Asks the server which update (if any) this device should install.
/// Never throws: every problem becomes a [UpdateCheckStatus.failed] result
/// with a message, so a quiet check at start-up can simply ignore it and a
/// manual "Check for updates" can show it.
class UpdateChecker {
  UpdateChecker({
    required this.api,
    required this.platform,
    required this.currentBuild,
    this.timeout = const Duration(seconds: 10),
  });

  final ApiClient api;

  /// "windows", "android", or null for a device that is never updated here.
  final String? platform;

  /// The build of the app that is running.
  final int currentBuild;

  final Duration timeout;

  Future<UpdateCheckResult> check() async {
    final platform = this.platform;

    if (platform == null) {
      return const UpdateCheckResult.noneOffered();
    }

    try {
      final response = await api.get(Endpoints.updateManifest).timeout(timeout);

      switch (response.statusCode) {
        case 200:
          break;
        case 404:
          return const UpdateCheckResult.noneOffered();
        case 401:
          return const UpdateCheckResult.failed(
            'The server did not accept the access token. Check it in Settings > Connection.',
          );
        case 503:
          return const UpdateCheckResult.failed(
            'The update information on the server is damaged. Ask whoever runs the server to publish the update again.',
          );
        default:
          debugPrint('[UpdateChecker] unexpected answer ${response.statusCode}');
          return const UpdateCheckResult.failed(
            'Could not check for updates. Try again later.',
          );
      }

      final offer = offerFromManifest(jsonDecode(response.body), platform);

      if (offer == null) {
        return const UpdateCheckResult.noneOffered();
      }

      return offer.isNewerThan(currentBuild)
          ? UpdateCheckResult.available(offer)
          : const UpdateCheckResult.upToDate();
    } on FormatException catch (error) {
      debugPrint('[UpdateChecker] unreadable answer: $error');
      return const UpdateCheckResult.failed(
        'The server sent update information the app does not understand.',
      );
    } on TimeoutException {
      return const UpdateCheckResult.failed(
        "Can't reach the server. Check the connection and try again.",
      );
    } catch (error) {
      debugPrint('[UpdateChecker] $error');
      return const UpdateCheckResult.failed(
        "Can't reach the server. Check the connection and try again.",
      );
    }
  }
}

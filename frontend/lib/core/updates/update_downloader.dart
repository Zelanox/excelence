import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../api/api_client.dart';
import '../api/endpoints.dart';
import 'update_offer.dart';
import 'update_types.dart';

export 'update_types.dart';

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

class _Stopped implements Exception {
  const _Stopped(this.message);

  final String message;
}

/// Downloads [offer] into [folder] and checks it.
///
/// The file is written under a ".part" name and given its real name only once
/// its size and SHA-256 match the offer. Whatever else happens - cancelled,
/// failed, damaged, disk full - the partial file is deleted, so the folder
/// only ever holds complete, verified packages. Never throws.
Future<UpdateDownloadResult> downloadUpdate({
  required ApiClient api,
  required UpdateOffer offer,
  required Directory folder,
  UpdateCancel? cancel,
  void Function(int received, int total)? onProgress,
}) async {
  final target = File('${folder.path}${Platform.pathSeparator}${offer.file}');
  final part = File('${target.path}.part');
  IOSink? sink;

  Future<void> removePart() async {
    try {
      if (await part.exists()) {
        await part.delete();
      }
    } catch (_) {
      // A leftover .part is replaced by the next download.
    }
  }

  try {
    await folder.create(recursive: true);
    await removePart();

    final writer = part.openWrite();
    sink = writer;

    final digest = _DigestSink();
    final hash = sha256.startChunkedConversion(digest);
    var received = 0;

    await api.streamGet(Endpoints.updateFile(offer.file), (response) async {
      if (response.statusCode != 200) {
        await response.stream.drain<void>();
        throw _Stopped(_messageForStatus(response.statusCode));
      }

      await for (final chunk in response.stream) {
        if (cancel?.isCancelled ?? false) {
          throw const _Stopped('');
        }

        received += chunk.length;

        if (received > offer.size) {
          throw const _Stopped(_damaged);
        }

        hash.add(chunk);
        writer.add(chunk);
        onProgress?.call(received, offer.size);
      }
    });

    if (cancel?.isCancelled ?? false) {
      throw const _Stopped('');
    }

    hash.close();
    await writer.flush();
    await writer.close();
    sink = null;

    if (received != offer.size || digest.value.toString() != offer.sha256) {
      throw const _Stopped(_damaged);
    }

    if (await target.exists()) {
      await target.delete();
    }

    await part.rename(target.path);

    return UpdateDownloadResult.done(target.path);
  } on _Stopped catch (stopped) {
    await _closeQuietly(sink);
    await removePart();

    return stopped.message.isEmpty
        ? const UpdateDownloadResult.cancelled()
        : UpdateDownloadResult.failed(stopped.message);
  } on FileSystemException catch (error) {
    debugPrint('[UpdateDownloader] file problem: $error');
    await _closeQuietly(sink);
    await removePart();

    return const UpdateDownloadResult.failed(
      'Could not save the update on this device. Check that there is free space and try again.',
    );
  } catch (error) {
    debugPrint('[UpdateDownloader] $error');
    await _closeQuietly(sink);
    await removePart();

    return const UpdateDownloadResult.failed(
      "Can't reach the server. Check the connection and try again.",
    );
  }
}

const _damaged =
    'The download was damaged, so nothing was installed. Try again.';

String _messageForStatus(int status) {
  switch (status) {
    case 401:
      return 'The server did not accept the access token. Check it in Settings > Connection.';
    case 404:
      return 'The server no longer has this update. Check for updates again.';
    default:
      return 'The server could not send the update. Try again later.';
  }
}

Future<void> _closeQuietly(IOSink? sink) async {
  try {
    await sink?.close();
  } catch (_) {
    // Already failed; the partial file is removed next.
  }
}

/// Lets the person stop a download that is running.
class UpdateCancel {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() => _cancelled = true;
}

enum UpdateDownloadStatus { done, cancelled, failed }

class UpdateDownloadResult {
  const UpdateDownloadResult._(this.status, {this.path, this.message = ''});

  const UpdateDownloadResult.done(String path)
      : this._(UpdateDownloadStatus.done, path: path);

  const UpdateDownloadResult.cancelled()
      : this._(UpdateDownloadStatus.cancelled);

  const UpdateDownloadResult.failed(String message)
      : this._(UpdateDownloadStatus.failed, message: message);

  final UpdateDownloadStatus status;

  /// Where the verified package is, for [UpdateDownloadStatus.done].
  final String? path;

  /// One sentence for the person, for [UpdateDownloadStatus.failed].
  final String message;
}

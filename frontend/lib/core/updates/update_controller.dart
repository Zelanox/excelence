import 'package:flutter/foundation.dart';

import 'app_version.dart';
import 'update_checker.dart';
import 'update_offer.dart';
import 'update_types.dart';

enum UpdateState {
  /// Nothing to show.
  idle,

  checking,

  /// This app is the newest one the server has (see [UpdateController.message]).
  upToDate,

  /// A newer build is offered: see [UpdateController.offer].
  available,

  downloading,

  /// The package is verified and the updater is being started.
  installing,

  /// Something went wrong: see [UpdateController.message].
  failed,
}

/// What the person sees and can do about an update (requirements H2).
///
/// It holds no platform code: checking, downloading, saving work and starting
/// the install are passed in, so the whole flow is tested with fakes.
class UpdateController extends ChangeNotifier {
  UpdateController({
    required this.readInstalled,
    required this.check,
    required this.download,
    required this.prepareInstall,
    required this.install,
    required this.quit,
  });

  final Future<InstalledVersion> Function() readInstalled;

  /// Asks the server; given the build of this app.
  final Future<UpdateCheckResult> Function(int currentBuild) check;

  final Future<UpdateDownloadResult> Function(
    UpdateOffer offer,
    UpdateCancel cancel,
    void Function(int received, int total) onProgress,
  ) download;

  /// Saves the person's work before the app closes. Null when it is safe to
  /// go on, otherwise a message and the install is not started.
  final Future<String?> Function() prepareInstall;

  /// Starts the updater for the verified package at the given path. Null when
  /// it started, otherwise a message.
  final Future<String?> Function(String packagePath) install;

  /// Closes the app (after the updater has started, or when a required update
  /// is refused).
  final void Function() quit;

  UpdateState _state = UpdateState.idle;
  UpdateOffer? _offer;
  String _message = '';
  double? _progress;
  InstalledVersion _installed = const InstalledVersion(version: '', build: 0);
  UpdateCancel? _cancel;

  UpdateState get state => _state;
  UpdateOffer? get offer => _offer;
  String get message => _message;

  /// 0 to 1 while downloading; null before the first bytes arrive.
  double? get progress => _progress;

  String get installedVersion => _installed.version;
  int get installedBuild => _installed.build;

  /// An offered update this app must install before it can be used.
  bool get isRequired => _offer?.isRequiredFor(_installed.build) ?? false;

  bool get isBusy =>
      _state == UpdateState.checking ||
      _state == UpdateState.downloading ||
      _state == UpdateState.installing;

  void _set(UpdateState state, {String message = ''}) {
    _state = state;
    _message = message;
    notifyListeners();
  }

  /// Asks the server whether there is a newer build.
  ///
  /// [quiet] is for the automatic check at start-up: only a real offer
  /// changes the state; "up to date" and every problem leave it idle.
  Future<void> checkNow({bool quiet = false}) async {
    if (isBusy) {
      return;
    }

    _offer = null;
    _set(UpdateState.checking);

    try {
      _installed = await readInstalled();
    } catch (error) {
      debugPrint('[UpdateController] cannot read the app version: $error');
      _set(
        quiet ? UpdateState.idle : UpdateState.failed,
        message: "Couldn't find out which version of Excelence this is.",
      );
      return;
    }

    final result = await check(_installed.build);

    switch (result.status) {
      case UpdateCheckStatus.available:
        _offer = result.offer;
        _set(UpdateState.available);
      case UpdateCheckStatus.upToDate:
        _set(quiet ? UpdateState.idle : UpdateState.upToDate);
      case UpdateCheckStatus.noneOffered:
        _set(
          quiet ? UpdateState.idle : UpdateState.upToDate,
          message: 'No update has been published for this device.',
        );
      case UpdateCheckStatus.failed:
        _set(
          quiet ? UpdateState.idle : UpdateState.failed,
          message: result.message,
        );
    }
  }

  /// Downloads the offered update, then installs it.
  Future<void> startUpdate() async {
    final offer = _offer;

    if (offer == null || isBusy) {
      return;
    }

    final cancel = UpdateCancel();
    _cancel = cancel;
    _progress = null;
    _set(UpdateState.downloading);

    final result = await download(offer, cancel, (received, total) {
      _progress = total > 0 ? received / total : null;
      notifyListeners();
    });

    _cancel = null;

    switch (result.status) {
      case UpdateDownloadStatus.cancelled:
        _set(UpdateState.available);
        return;
      case UpdateDownloadStatus.failed:
        _set(UpdateState.failed, message: result.message);
        return;
      case UpdateDownloadStatus.done:
        break;
    }

    _set(UpdateState.installing);

    final problem = await prepareInstall();

    if (problem != null) {
      _set(UpdateState.failed, message: problem);
      return;
    }

    final failure = await install(result.path!);

    if (failure != null) {
      _set(UpdateState.failed, message: failure);
      return;
    }

    quit();
  }

  /// Stops a download that is running (it returns to the offer).
  void cancelDownload() => _cancel?.cancel();

  /// "Try again" after a problem: the download again if there is an offer,
  /// otherwise the check again.
  Future<void> retry() => _offer != null ? startUpdate() : checkNow();

  /// "Later", "OK" or "Close": forget what was shown. Does nothing while
  /// something is running.
  void dismiss() {
    if (isBusy) {
      return;
    }

    _set(UpdateState.idle);
  }
}

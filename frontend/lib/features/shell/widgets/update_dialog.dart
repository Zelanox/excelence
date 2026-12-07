import 'package:flutter/material.dart';

import '../../../app/app_text.dart';
import '../../../core/updates/update_controller.dart';

final Set<UpdateController> _openFor = {};

/// Shows the update dialog and keeps it up to date with [controller] until
/// the person closes it. Only one is ever open.
Future<void> showUpdateDialog(
  BuildContext context,
  UpdateController controller,
) async {
  if (!_openFor.add(controller)) {
    return;
  }

  try {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => UpdateDialog(controller: controller),
    );
  } finally {
    _openFor.remove(controller);
  }
}

/// Help > Check for updates: opens the dialog straight away (it says
/// "Checking...") and reports whatever the check finds.
Future<void> checkForUpdatesManually(
  BuildContext context,
  UpdateController controller,
) async {
  final shown = showUpdateDialog(context, controller);
  await controller.checkNow();
  await shown;
}

class UpdateDialog extends StatelessWidget {
  const UpdateDialog({super.key, required this.controller});

  final UpdateController controller;

  void _close(BuildContext context) {
    controller.dismiss();
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final state = controller.state;

        // Back and Escape never close it: the buttons do, so a download or a
        // required update cannot be left by accident.
        return PopScope(
          canPop: false,
          child: AlertDialog(
            key: const ValueKey('update-dialog'),
            title: Text(appText(context, _title(state))),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: SingleChildScrollView(child: _content(context, state)),
            ),
            actions: _actions(context, state),
          ),
        );
      },
    );
  }

  String _title(UpdateState state) {
    switch (state) {
      case UpdateState.checking:
        return 'Checking for updates';
      case UpdateState.upToDate:
        return "You're up to date";
      case UpdateState.available:
        return controller.isRequired ? 'Update required' : 'Update available';
      case UpdateState.downloading:
        return 'Downloading the update';
      case UpdateState.installing:
        return 'Installing the update';
      case UpdateState.failed:
        return "The update didn't finish";
      case UpdateState.idle:
        return 'Updates';
    }
  }

  Widget _content(BuildContext context, UpdateState state) {
    final offer = controller.offer;

    switch (state) {
      case UpdateState.checking:
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: LinearProgressIndicator(),
        );
      case UpdateState.upToDate:
        final message = controller.message;
        return Text(
          message.isNotEmpty
              ? appText(context, message)
              : '${appText(context, 'Excelence is the latest version')} (${controller.installedVersion}).',
        );
      case UpdateState.available:
        if (offer == null) {
          return const SizedBox.shrink();
        }

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${appText(context, 'Version')} ${offer.version} '
              '${appText(context, 'is ready. You have')} ${controller.installedVersion}.',
            ),
            if (controller.isRequired) ...[
              const SizedBox(height: 8),
              Text(
                appText(
                  context,
                  'This update is required to keep using Excelence.',
                ),
              ),
            ],
            if (offer.notes.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                appText(context, "What's new"),
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const SizedBox(height: 4),
              Text(offer.notes),
            ],
          ],
        );
      case UpdateState.downloading:
        final progress = controller.progress;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LinearProgressIndicator(
              key: const ValueKey('update-progress'),
              value: progress,
            ),
            const SizedBox(height: 8),
            Text(progress == null ? '...' : '${(progress * 100).floor()}%'),
          ],
        );
      case UpdateState.installing:
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const LinearProgressIndicator(),
            const SizedBox(height: 8),
            Text(
              appText(
                context,
                'Excelence will close and open again in a moment.',
              ),
            ),
          ],
        );
      case UpdateState.failed:
        return Text(appText(context, controller.message));
      case UpdateState.idle:
        return const SizedBox.shrink();
    }
  }

  List<Widget> _actions(BuildContext context, UpdateState state) {
    switch (state) {
      case UpdateState.upToDate:
        return [
          TextButton(
            onPressed: () => _close(context),
            child: Text(appText(context, 'OK')),
          ),
        ];
      case UpdateState.available:
        return [
          if (controller.isRequired)
            TextButton(
              key: const ValueKey('update-quit'),
              onPressed: controller.quit,
              child: Text(appText(context, 'Quit')),
            )
          else
            TextButton(
              key: const ValueKey('update-later'),
              onPressed: () => _close(context),
              child: Text(appText(context, 'Later')),
            ),
          FilledButton(
            key: const ValueKey('update-now'),
            onPressed: controller.startUpdate,
            child: Text(appText(context, 'Update now')),
          ),
        ];
      case UpdateState.downloading:
        return [
          TextButton(
            key: const ValueKey('update-cancel'),
            onPressed: controller.cancelDownload,
            child: Text(appText(context, 'Cancel')),
          ),
        ];
      case UpdateState.failed:
        return [
          if (controller.isRequired)
            TextButton(
              key: const ValueKey('update-quit'),
              onPressed: controller.quit,
              child: Text(appText(context, 'Quit')),
            )
          else
            TextButton(
              key: const ValueKey('update-close'),
              onPressed: () => _close(context),
              child: Text(appText(context, 'Close')),
            ),
          FilledButton(
            key: const ValueKey('update-retry'),
            onPressed: controller.retry,
            child: Text(appText(context, 'Try again')),
          ),
        ];
      case UpdateState.checking:
      case UpdateState.installing:
      case UpdateState.idle:
        return const [];
    }
  }
}

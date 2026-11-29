import 'package:flutter/material.dart';

import '../../../app/app_text.dart';
import '../../../core/live/live_connection.dart';
import '../../../core/preferences/app_preferences.dart';
import '../../spreadsheet/controllers/spreadsheet_controller.dart';
import '../../spreadsheet/controllers/viewport_controller.dart';

/// The desktop status bar: save state, quick-add-row field, active sheet
/// name, and zoom level. On touch layouts it prioritizes a larger quick-add
/// field and compact save/live status; the active sheet is shown in the tabs.
///
/// Previously every value here (`"Ready"`, `"Sheet1"`, `"100%"`) was a
/// hardcoded string reflecting nothing real. Each is now wired to actual
/// controller state - see [SpreadsheetController.isSaving] for save
/// state, the active sheet's name for the sheet-name display, and
/// [ViewportController]'s viewport.zoom for zoom - rather than removed,
/// since all three correspond to something the app genuinely tracks;
/// only the toolbar's fully-decorative icons (nothing behind them at
/// all) were actually removed as part of this cleanup.
class StatusBar extends StatelessWidget {
  const StatusBar({
    super.key,
    required this.spreadsheetController,
    required this.viewportController,
  });

  final SpreadsheetController spreadsheetController;
  final ViewportController viewportController;

  @override
  Widget build(BuildContext context) {
    final platform = Theme.of(context).platform;
    final touchLayout =
        platform == TargetPlatform.android || platform == TargetPlatform.iOS;

    return Container(
      height: touchLayout ? 52 : 28,
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(top: BorderSide(color: Colors.grey.shade300)),
      ),
      child: AnimatedBuilder(
        animation: Listenable.merge([
          spreadsheetController,
          viewportController,
        ]),
        builder: (context, _) {
          final sheet = spreadsheetController.spreadsheet?.activeSheet;
          final zoomPercent = (viewportController.viewport.zoom * 100).round();
          final saveStatus = appText(
            context,
            spreadsheetController.isSaving
                ? 'Saving...'
                : spreadsheetController.hasUnsavedChanges
                ? 'Unsaved changes'
                : 'All changes saved',
          );

          if (touchLayout) {
            return Row(
              children: [
                Expanded(
                  flex: 2,
                  child: Tooltip(
                    message: saveStatus,
                    child: Text(
                      saveStatus,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: Colors.grey.shade600),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 3,
                  child: _QuickAddRowField(
                    spreadsheetController: spreadsheetController,
                    touchLayout: true,
                  ),
                ),
                const SizedBox(width: 8),
                _LiveIndicator(
                  controller: spreadsheetController,
                  compact: true,
                ),
              ],
            );
          }

          return Row(
            children: [
              Text(
                // Autosave runs a moment after the last change, so there's
                // a short "Unsaved changes" window between editing and
                // "Saving...".
                saveStatus,
                style: TextStyle(color: Colors.grey.shade600),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: _QuickAddRowField(
                  spreadsheetController: spreadsheetController,
                ),
              ),
              const SizedBox(width: 16),
              _LiveIndicator(controller: spreadsheetController),
              const SizedBox(width: 16),
              Text(sheet?.name ?? ''),
              const SizedBox(width: 20),
              Text('$zoomPercent%'),
            ],
          );
        },
      ),
    );
  }
}

/// Who is here, and whether live updates are working: the number of people
/// connected to the document (names in the tooltip), or a note that the
/// connection is being (re)established or has been stopped. Shows nothing
/// when live updates are not in use.
class _LiveIndicator extends StatelessWidget {
  const _LiveIndicator({required this.controller, this.compact = false});

  final SpreadsheetController controller;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final state = controller.liveState;

    if (state == null || state == LiveState.idle) {
      return const SizedBox.shrink();
    }

    if (state == LiveState.connected) {
      final people = controller.livePeople;
      final names = people
          .map((person) => person.name.isEmpty ? person.id : person.name)
          .join(', ');

      return Tooltip(
        message: names.isEmpty
            ? appText(context, 'Live updates on')
            : '${appText(context, 'Here now: ')}$names',
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.people_outline, size: 16, color: Colors.grey.shade600),
            const SizedBox(width: 4),
            Text(
              '${people.length}',
              style: TextStyle(color: Colors.grey.shade600),
            ),
          ],
        ),
      );
    }

    final stopped = state == LiveState.stopped;
    final color = Colors.orange.shade800;
    final message = stopped
        ? (controller.liveError ??
              appText(
                context,
                'The server stopped live updates for this window. Open the document again to resume.',
              ))
        : appText(context, 'Not connected to the server. Trying again...');

    if (compact) {
      return Tooltip(
        message: message,
        child: Icon(
          stopped ? Icons.sync_disabled : Icons.sync_problem,
          size: 20,
          color: color,
        ),
      );
    }

    return Tooltip(
      message: message,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            stopped ? Icons.sync_disabled : Icons.sync_problem,
            size: 16,
            color: color,
          ),
          const SizedBox(width: 4),
          Text(
            stopped
                ? appText(context, 'Live updates off')
                : state == LiveState.connecting
                ? appText(context, 'Connecting...')
                : appText(context, 'Reconnecting...'),
            style: TextStyle(color: color),
          ),
        ],
      ),
    );
  }
}

/// The status bar's quick-add-row field: typing a value and pressing
/// Enter appends a new row to the active sheet with that value in its
/// first column (see
/// SpreadsheetController.appendRowWithFirstColumnValue). Deliberately a
/// StatefulWidget of its own rather than inline in StatusBar.build, so
/// its TextEditingController survives StatusBar's AnimatedBuilder
/// rebuilds (save-state/zoom changes firing mid-typing shouldn't reset
/// whatever the user has half-typed).
class _QuickAddRowField extends StatefulWidget {
  const _QuickAddRowField({
    required this.spreadsheetController,
    this.touchLayout = false,
  });

  final SpreadsheetController spreadsheetController;
  final bool touchLayout;

  @override
  State<_QuickAddRowField> createState() => _QuickAddRowFieldState();
}

class _QuickAddRowFieldState extends State<_QuickAddRowField> {
  final _controller = TextEditingController();
  bool _isSubmitting = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _handleSubmit(String value) async {
    if (_isSubmitting) {
      return;
    }

    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      return;
    }

    setState(() => _isSubmitting = true);
    try {
      await widget.spreadsheetController.appendRowWithFirstColumnValue(trimmed);
      _controller.clear();

      // Optionally filter the sheet by what was just typed, so the new
      // row (and any look-alikes) is right there to fill in. Its own
      // try/catch: the row WAS added, so a failed search must not be
      // reported as a failed add.
      if (await const AppPreferences().getAutoSearchAfterAddRow()) {
        try {
          await widget.spreadsheetController.search(trimmed);
        } catch (error) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  '${appText(context, 'Row added, but searching failed: ')}$error',
                ),
              ),
            );
          }
        }
      }
    } catch (error) {
      // Same convention as SpreadsheetGrid._showError: a snackbar, since
      // this is a direct user-initiated action awaiting its own result
      // (unlike a background fire-and-forget save, where
      // lastSaveError/isSaving are the right surface - insertRow here
      // is awaited directly and can genuinely throw, so silently
      // swallowing it would leave the user's typed value stuck with no
      // feedback at all).
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${appText(context, 'Failed to add row: ')}$error'),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: widget.touchLayout ? 44 : 22,
      child: TextField(
        controller: _controller,
        enabled: !_isSubmitting,
        style: TextStyle(fontSize: widget.touchLayout ? 16 : 12),
        textAlignVertical: TextAlignVertical.center,
        decoration: InputDecoration(
          isDense: true,
          contentPadding: EdgeInsets.symmetric(
            horizontal: 8,
            vertical: widget.touchLayout ? 10 : 0,
          ),
          hintText: appText(context, 'Add row with value...'),
          hintStyle: TextStyle(fontSize: 12, color: Colors.grey.shade400),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(4),
            borderSide: BorderSide(color: Colors.grey.shade300),
          ),
        ),
        onSubmitted: _handleSubmit,
      ),
    );
  }
}

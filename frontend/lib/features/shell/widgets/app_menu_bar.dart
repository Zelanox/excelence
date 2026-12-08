import 'package:flutter/material.dart';

import '../../../app/app_text.dart';
import '../../../core/updates/update_controller.dart';
import '../../spreadsheet/controllers/spreadsheet_controller.dart';
import '../dictation_controller.dart';
import '../file_actions.dart';
import 'update_dialog.dart';

bool _isTouchLayout(BuildContext context) {
  final platform = Theme.of(context).platform;
  return platform == TargetPlatform.android || platform == TargetPlatform.iOS;
}

Widget _menuLabel(
  BuildContext context,
  String label, {
  required bool touchLayout,
}) {
  return ConstrainedBox(
    key: ValueKey('menu-trigger-$label'),
    constraints: BoxConstraints(
      minWidth: touchLayout ? 48 : 0,
      minHeight: touchLayout ? 48 : 0,
    ),
    child: Padding(
      padding: EdgeInsets.symmetric(
        horizontal: touchLayout ? 8 : 0,
        vertical: touchLayout ? 12 : 6,
      ),
      child: Center(child: Text(appText(context, label))),
    ),
  );
}

/// Menu items that are planned but not built yet. They are shown greyed out
/// so the menus already have their final shape; an item moves out of this
/// list (and becomes a working one) when its feature is implemented.
/// "-" is a divider.
const Map<String, List<String>> plannedMenuItems = {
  'File': ['Import...', 'Download as...', 'Print...'],
  'Edit': ['Find and replace...', 'Select all', 'Clear formatting'],
  'View': [
    'Freeze rows and columns',
    'Show gridlines',
    'Zoom...',
    'Full screen',
  ],
  'Insert': ['Chart', 'Image', 'Link', 'Comment'],
  'Data': [
    'Sort range...',
    'Create a filter',
    'Data validation...',
    'Remove duplicates',
  ],
  'Tools': ['Spell check'],
  'Help': ['Keyboard shortcuts', 'About Excelence'],
};

List<PopupMenuEntry<T>> _plannedEntries<T>(BuildContext context, String menu) {
  return <PopupMenuEntry<T>>[
    for (final item in plannedMenuItems[menu] ?? const <String>[])
      if (item == '-')
        const PopupMenuDivider()
      else
        PopupMenuItem<T>(enabled: false, child: Text(appText(context, item))),
  ];
}

/// A top-level menu whose items are all planned (greyed out).
class _PlannedMenu extends StatelessWidget {
  const _PlannedMenu(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    final touchLayout = _isTouchLayout(context);

    return PopupMenuButton<Object>(
      tooltip: '',
      offset: const Offset(0, 24),
      itemBuilder: (context) => _plannedEntries<Object>(context, label),
      child: _menuLabel(context, label, touchLayout: touchLayout),
    );
  }
}

/// The Help menu: Check for updates works where the app can update itself;
/// the rest is planned.
class _HelpMenu extends StatelessWidget {
  const _HelpMenu({required this.updates});

  final UpdateController? updates;

  @override
  Widget build(BuildContext context) {
    final touchLayout = _isTouchLayout(context);
    final updates = this.updates;

    return PopupMenuButton<String>(
      tooltip: '',
      offset: const Offset(0, 24),
      onSelected: (_) {
        if (updates != null) {
          checkForUpdatesManually(context, updates);
        }
      },
      itemBuilder: (context) => [
        if (updates != null) ...[
          PopupMenuItem<String>(
            value: 'updates',
            child: Text(appText(context, 'Check for updates...')),
          ),
          const PopupMenuDivider(),
        ],
        ..._plannedEntries<String>(context, 'Help'),
      ],
      child: _menuLabel(context, 'Help', touchLayout: touchLayout),
    );
  }
}

/// The Tools menu: Speech to text works (PCs only); the rest is planned.
class _ToolsMenu extends StatelessWidget {
  const _ToolsMenu({required this.dictation});

  final DictationController dictation;

  @override
  Widget build(BuildContext context) {
    final touchLayout = _isTouchLayout(context);

    return PopupMenuButton<String>(
      tooltip: '',
      offset: const Offset(0, 24),
      onSelected: (_) => dictation.toggle(),
      itemBuilder: (context) => [
        PopupMenuItem<String>(
          value: 'speech',
          enabled: dictation.canStart || dictation.isListening,
          child: Text(
            dictation.isListening
                ? appText(context, 'Stop speech to text (Ctrl+Shift+M)')
                : appText(context, 'Speech to text (Ctrl+Shift+M)'),
          ),
        ),
        ..._plannedEntries<String>(context, 'Tools'),
      ],
      child: _menuLabel(context, 'Tools', touchLayout: touchLayout),
    );
  }
}

class _EditMenu extends StatelessWidget {
  const _EditMenu({required this.spreadsheetController});

  final SpreadsheetController spreadsheetController;

  @override
  Widget build(BuildContext context) {
    final touchLayout = _isTouchLayout(context);
    return PopupMenuButton<String>(
      tooltip: '',
      offset: const Offset(0, 24),
      onSelected: (action) {
        if (action == 'reorder_columns') {
          spreadsheetController.setColumnReorderMode(
            !spreadsheetController.isColumnReorderMode,
          );
        }
      },
      itemBuilder: (context) => [
        CheckedPopupMenuItem<String>(
          value: 'reorder_columns',
          enabled: spreadsheetController.hasDocument,
          checked: spreadsheetController.isColumnReorderMode,
          child: Text(
            appText(
              context,
              spreadsheetController.isColumnReorderMode
                  ? 'Finish reordering columns'
                  : 'Reorder columns',
            ),
          ),
        ),
        const PopupMenuDivider(),
        ..._plannedEntries<String>(context, 'Edit'),
      ],
      child: _menuLabel(context, 'Edit', touchLayout: touchLayout),
    );
  }
}

enum _FileMenuAction {
  newDocument,
  openDocument,
  saveDocument,
  saveAs,
  rename,
  close,
  delete,
}

/// The app's top menu bar. The File menu's document actions work (what each
/// one does lives in [FileActions]); every other item is a greyed-out
/// placeholder listed in [plannedMenuItems] until its feature is built.
class AppMenuBar extends StatelessWidget {
  const AppMenuBar({
    super.key,
    required this.spreadsheetController,
    this.dictation,
    this.updates,
  });

  final SpreadsheetController spreadsheetController;

  /// Speech to text. When set and supported, the Tools menu offers it.
  final DictationController? dictation;

  /// Updating the app itself. Null where the app cannot do that (Help then
  /// has no "Check for updates").
  final UpdateController? updates;

  Future<void> _handleFileAction(BuildContext context, _FileMenuAction action) {
    switch (action) {
      case _FileMenuAction.newDocument:
        return FileActions.newDocument(context, spreadsheetController);
      case _FileMenuAction.openDocument:
        return FileActions.openDocument(context, spreadsheetController);
      case _FileMenuAction.saveDocument:
        return FileActions.save(context, spreadsheetController);
      case _FileMenuAction.saveAs:
        return FileActions.saveAs(context, spreadsheetController);
      case _FileMenuAction.rename:
        return FileActions.rename(context, spreadsheetController);
      case _FileMenuAction.close:
        return FileActions.close(context, spreadsheetController);
      case _FileMenuAction.delete:
        return FileActions.delete(context, spreadsheetController);
    }
  }

  @override
  Widget build(BuildContext context) {
    final touchLayout = _isTouchLayout(context);

    return Container(
      height: touchLayout ? 52 : 36,
      width: double.infinity,
      padding: EdgeInsets.symmetric(horizontal: touchLayout ? 8 : 12),
      alignment: AlignmentDirectional.centerStart,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(bottom: BorderSide(color: Colors.grey.shade300)),
      ),
      // Scrolls sideways instead of overflowing on a very narrow screen.
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            PopupMenuButton<_FileMenuAction>(
              tooltip: '',
              offset: const Offset(0, 24),
              onSelected: (action) => _handleFileAction(context, action),
              itemBuilder: (context) {
                // Read when the menu opens: document items need an open
                // document, and nothing is offered while another file action
                // is still running.
                final idle = !spreadsheetController.isFileActionBusy;
                final onDocument = idle && spreadsheetController.hasDocument;

                return [
                  PopupMenuItem(
                    value: _FileMenuAction.newDocument,
                    enabled: idle,
                    child: Text(appText(context, 'New')),
                  ),
                  PopupMenuItem(
                    value: _FileMenuAction.openDocument,
                    enabled: idle,
                    child: Text(appText(context, 'Open...')),
                  ),
                  const PopupMenuDivider(),
                  PopupMenuItem(
                    value: _FileMenuAction.saveDocument,
                    enabled: onDocument,
                    child: Text(appText(context, 'Save')),
                  ),
                  PopupMenuItem(
                    value: _FileMenuAction.saveAs,
                    enabled: onDocument,
                    child: Text(appText(context, 'Save as...')),
                  ),
                  PopupMenuItem(
                    value: _FileMenuAction.rename,
                    enabled: onDocument,
                    child: Text(appText(context, 'Rename...')),
                  ),
                  const PopupMenuDivider(),
                  PopupMenuItem(
                    value: _FileMenuAction.close,
                    enabled: onDocument,
                    child: Text(appText(context, 'Close')),
                  ),
                  PopupMenuItem(
                    value: _FileMenuAction.delete,
                    enabled: onDocument,
                    child: Text(appText(context, 'Delete...')),
                  ),
                  const PopupMenuDivider(),
                  ..._plannedEntries<_FileMenuAction>(context, 'File'),
                ];
              },
              child: _menuLabel(context, 'File', touchLayout: touchLayout),
            ),
            SizedBox(width: touchLayout ? 8 : 20),
            _EditMenu(spreadsheetController: spreadsheetController),
            SizedBox(width: touchLayout ? 8 : 20),
            const _PlannedMenu('View'),
            SizedBox(width: touchLayout ? 8 : 20),
            const _PlannedMenu('Insert'),
            SizedBox(width: touchLayout ? 8 : 20),
            const _PlannedMenu('Data'),
            SizedBox(width: touchLayout ? 8 : 20),
            if (dictation != null && dictation!.isSupported)
              _ToolsMenu(dictation: dictation!)
            else
              const _PlannedMenu('Tools'),
            SizedBox(width: touchLayout ? 8 : 20),
            _HelpMenu(updates: updates),
          ],
        ),
      ),
    );
  }
}

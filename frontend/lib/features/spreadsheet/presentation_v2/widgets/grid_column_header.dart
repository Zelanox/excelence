import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../app/app_text.dart';
import '../../controllers/spreadsheet_controller.dart';
import '../column_naming.dart';

/// Displays one column's header.
///
/// Shows the column's REAL backend header name (e.g. "Name", "Age") when
/// one is known - the backend is the source of truth for header names,
/// tracked in SheetModel.headers. Only a column with no tracked name yet
/// (index beyond the known headers list - practically, a column inserted
/// this session before its response round-tripped) falls back to a
/// placeholder letter (A, B, C...) via columnLetterName.
///
/// A single tap toggles this column's sort - unsorted -> ascending ->
/// descending -> removed - and shows its priority and direction. New columns
/// are appended as lower-priority sort keys. Right-clicking (or double-tapping) shows/
/// starts a small rename/delete interaction. Rename swaps the header
/// into an inline TextField, committed on Enter/blur and cancelled on
/// Escape - the same edit-in-place-then-commit shape GridCell uses for
/// cell editing, kept local to this widget's State since a header's
/// in-progress rename text is transient input state, not committed
/// spreadsheet data.
class GridColumnHeader extends StatefulWidget {
  const GridColumnHeader({
    super.key,
    required this.columnIndex,
    required this.width,
    required this.spreadsheetController,
    this.onRenamingChanged,
    this.onResize,
    this.onResizeEnd,
    this.onAutoFit,
  });

  final int columnIndex;

  /// This column's current rendered width - needed here only to seed the
  /// drag handle's running total at drag-start (see _ResizeHandle); the
  /// actual layout width is controlled by the parent grid's
  /// columnBuilder, not by this widget.
  final double width;

  final SpreadsheetController spreadsheetController;

  /// Notifies the parent grid when this header starts/stops renaming, so
  /// the grid can suspend its own focus-stealing and keystroke handling
  /// while this header's inline TextField owns keyboard input.
  final ValueChanged<bool>? onRenamingChanged;

  /// Called continuously (every drag-move frame) with a candidate new
  /// width while the right-edge resize handle is being dragged. The
  /// parent grid applies this locally without a backend call - see
  /// SpreadsheetGrid._handleColumnResize.
  final ValueChanged<double>? onResize;

  /// Called once, with the final width, when a resize drag ends. This is
  /// where the parent grid actually persists the new width to the
  /// backend - see SpreadsheetGrid._handleColumnResizeEnd.
  final ValueChanged<double>? onResizeEnd;

  /// Called when the resize handle is double-tapped: the parent grid
  /// sizes this column to fit its widest content, as Excel does on a
  /// double-click of a column border.
  final VoidCallback? onAutoFit;

  @override
  State<GridColumnHeader> createState() => _GridColumnHeaderState();
}

class _GridColumnHeaderState extends State<GridColumnHeader> {
  bool _isRenaming = false;
  TextEditingController? _textController;
  FocusNode? _focusNode;

  @override
  void dispose() {
    if (_isRenaming) {
      widget.onRenamingChanged?.call(false);
    }
    _textController?.dispose();
    _focusNode?.dispose();
    super.dispose();
  }

  String? get _currentName {
    final headers =
        widget.spreadsheetController.spreadsheet?.activeSheet.headers;
    if (headers == null ||
        widget.columnIndex < 0 ||
        widget.columnIndex >= headers.length) {
      return null;
    }
    return headers[widget.columnIndex];
  }

  String get _displayName =>
      _currentName ?? columnLetterName(widget.columnIndex);

  KeyEventResult _handleRenameKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _cancelRename();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _startRenaming() {
    final name = _currentName;
    if (name == null) {
      // No tracked backend name yet (still a placeholder letter) - there's
      // nothing real to rename until this column round-trips through an
      // insert response.
      return;
    }

    final controller = TextEditingController(text: name);
    final focusNode = FocusNode(
      debugLabel: 'ColumnHeaderRename',
      onKeyEvent: _handleRenameKeyEvent,
    );

    setState(() {
      _isRenaming = true;
      _textController = controller;
      _focusNode = focusNode;
    });
    widget.onRenamingChanged?.call(true);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      focusNode.requestFocus();
      controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: controller.text.length,
      );
    });
  }

  Future<void> _commitRename() async {
    if (!_isRenaming) return;

    final oldName = _currentName;
    final newName = _textController?.text.trim() ?? '';

    final controller = _textController;
    final focusNode = _focusNode;

    setState(() {
      _isRenaming = false;
      _textController = null;
      _focusNode = null;
    });
    widget.onRenamingChanged?.call(false);
    controller?.dispose();
    focusNode?.dispose();

    if (oldName == null || newName.isEmpty || newName == oldName) {
      return;
    }

    try {
      await widget.spreadsheetController.renameColumn(
        oldName: oldName,
        newName: newName,
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${appText(context, 'Failed to rename column: ')}$error',
            ),
          ),
        );
      }
    }
  }

  void _cancelRename() {
    if (!_isRenaming) return;

    final controller = _textController;
    final focusNode = _focusNode;

    setState(() {
      _isRenaming = false;
      _textController = null;
      _focusNode = null;
    });
    widget.onRenamingChanged?.call(false);
    controller?.dispose();
    focusNode?.dispose();
  }

  Future<void> _deleteColumn() async {
    final name = _currentName;
    if (name == null) {
      return;
    }

    try {
      await widget.spreadsheetController.deleteColumn(name: name);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${appText(context, 'Failed to delete column: ')}$error',
            ),
          ),
        );
      }
    }
  }

  Future<void> _toggleSort() async {
    final name = _currentName;
    if (name == null) {
      // No real backend name yet - nothing meaningful to sort by until
      // this column round-trips through an insert response.
      return;
    }

    try {
      await widget.spreadsheetController.toggleSort(name);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${appText(context, 'Failed to sort: ')}$error'),
          ),
        );
      }
    }
  }

  Future<void> _sortAscending() async {
    final name = _currentName;
    if (name == null) return;
    try {
      await widget.spreadsheetController.sort(column: name, ascending: true);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${appText(context, 'Failed to sort: ')}$error'),
          ),
        );
      }
    }
  }

  Future<void> _sortDescending() async {
    final name = _currentName;
    if (name == null) return;
    try {
      await widget.spreadsheetController.sort(column: name, ascending: false);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${appText(context, 'Failed to sort: ')}$error'),
          ),
        );
      }
    }
  }

  Future<void> _moveColumn(int from, int to) async {
    final sheet = widget.spreadsheetController.spreadsheet?.activeSheet;
    if (sheet == null) return;
    final count = sheet.headers.length;
    final sourceIndex = sheet.isRtl ? count - 1 - from : from;
    final targetIndex = sheet.isRtl ? count - 1 - to : to;

    try {
      await widget.spreadsheetController.moveColumn(
        fromIndex: sourceIndex,
        toIndex: targetIndex,
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${appText(context, 'Failed to reorder columns: ')}$error',
            ),
          ),
        );
      }
    }
  }

  Future<void> _showContextMenu(BuildContext context, Offset position) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;

    final selected = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        position & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        PopupMenuItem(
          value: 'sort_asc',
          child: Text(appText(context, 'Sort ascending')),
        ),
        PopupMenuItem(
          value: 'sort_desc',
          child: Text(appText(context, 'Sort descending')),
        ),
        PopupMenuItem(
          value: 'rename',
          child: Text(appText(context, 'Rename column')),
        ),
        PopupMenuItem(
          value: 'delete',
          child: Text(appText(context, 'Delete column')),
        ),
      ],
    );

    if (!mounted) return;

    switch (selected) {
      case 'sort_asc':
        _sortAscending();
        break;
      case 'sort_desc':
        _sortDescending();
        break;
      case 'rename':
        _startRenaming();
        break;
      case 'delete':
        _deleteColumn();
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = _currentName;
    final sheet = widget.spreadsheetController.spreadsheet?.activeSheet;
    final dragIndex = sheet?.isRtl == true
        ? sheet!.headers.length - 1 - widget.columnIndex
        : widget.columnIndex;
    final sortPriority = name == null
        ? null
        : widget.spreadsheetController.sortPriorityFor(name);
    final sortAscending = name == null
        ? true
        : widget.spreadsheetController.sortDirectionFor(name) ?? true;

    final header = GestureDetector(
      onSecondaryTapDown: (details) =>
          _showContextMenu(context, details.globalPosition),
      onLongPressStart: (details) =>
          _showContextMenu(context, details.globalPosition),
      onDoubleTap: _startRenaming,
      onTap: _isRenaming || widget.spreadsheetController.isColumnReorderMode
          ? null
          : _toggleSort,
      child: Container(
        decoration: BoxDecoration(
          color: widget.spreadsheetController.isColumnReorderMode
              ? Colors.amber.shade100
              : Colors.grey.shade200,
          border: BorderDirectional(
            end: BorderSide(color: Colors.grey.shade400),
            bottom: BorderSide(color: Colors.grey.shade400),
          ),
        ),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: _isRenaming
            ? TextField(
                controller: _textController,
                focusNode: _focusNode,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
                decoration: const InputDecoration(
                  isDense: true,
                  contentPadding: EdgeInsets.zero,
                  border: InputBorder.none,
                ),
                onSubmitted: (_) => _commitRename(),
                onTapOutside: (_) => _commitRename(),
              )
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      _displayName,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (widget.spreadsheetController.isColumnReorderMode) ...[
                    const SizedBox(width: 2),
                    const Icon(Icons.drag_indicator, size: 14),
                  ],
                  if (sortPriority != null) ...[
                    const SizedBox(width: 2),
                    Text(
                      '$sortPriority${sortAscending ? '↑' : '↓'}',
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ],
              ),
      ),
    );

    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (widget.spreadsheetController.isColumnReorderMode)
          DragTarget<int>(
            onWillAcceptWithDetails: (details) => details.data != dragIndex,
            onAcceptWithDetails: (details) =>
                _moveColumn(details.data, dragIndex),
            builder: (context, candidates, rejected) => Draggable<int>(
              data: dragIndex,
              feedback: Material(
                elevation: 4,
                child: Container(
                  width: widget.width,
                  height: 40,
                  alignment: Alignment.center,
                  color: Colors.amber.shade100,
                  child: Text(_displayName),
                ),
              ),
              childWhenDragging: Opacity(opacity: 0.35, child: header),
              child: header,
            ),
          )
        else
          header,
        if (widget.onResize != null)
          // On the END edge: a column is laid out growing away from its
          // start, so the end edge is the one that actually moves when the
          // width changes - which is what a drag handle must sit on.
          // (Right edge in LTR, left edge in RTL.)
          PositionedDirectional(
            end: 0,
            top: 0,
            bottom: 0,
            child: _ResizeHandle(
              startWidth: widget.width,
              onResize: widget.onResize!,
              onResizeEnd: widget.onResizeEnd,
              onAutoFit: widget.onAutoFit,
            ),
          ),
      ],
    );
  }
}

/// A narrow draggable strip on a column header's END edge (right edge in
/// LTR, left edge in RTL - see PositionedDirectional above), Excel/
/// Sheets-style. Double-tapping it fits the column to its content. Reports a running candidate width via [onResize] on
/// every drag-move frame (for live visual feedback - see
/// SpreadsheetGrid._handleColumnResize), then [onResizeEnd] exactly once
/// when the drag completes (for backend persistence - see
/// SpreadsheetGrid._handleColumnResizeEnd).
///
/// Deliberately stateless about the running width beyond one drag
/// gesture: [startWidth] is read fresh at onPanStart rather than kept as
/// State, since the "current width" always lives in the parent grid
/// (via SheetModel.columnWidths) - this handle only ever computes a
/// delta from wherever that width already was.
class _ResizeHandle extends StatefulWidget {
  const _ResizeHandle({
    required this.startWidth,
    required this.onResize,
    this.onResizeEnd,
    this.onAutoFit,
  });

  final double startWidth;
  final ValueChanged<double> onResize;
  final ValueChanged<double>? onResizeEnd;
  final VoidCallback? onAutoFit;

  @override
  State<_ResizeHandle> createState() => _ResizeHandleState();
}

class _ResizeHandleState extends State<_ResizeHandle> {
  /// The narrowest a column can be dragged to. Prevents a fast/careless
  /// drag from collapsing a column to zero or negative width, which
  /// would make it unrecoverable by dragging (no visible edge left to
  /// grab) short of the backend's own width validation ever getting
  /// exercised.
  static const double _minWidth = 32.0;

  double? _dragStartWidth;
  double _dragStartX = 0;
  double _liveWidth = 0;
  bool _isHovering = false;

  /// True when dragging this handle toward negative x (visually LEFT)
  /// should WIDEN the column. The handle is on the column's END edge:
  /// the right edge in LTR (drag right to widen) and the LEFT edge in RTL
  /// (drag left to widen) - the column grows away from its start edge in
  /// both. Read from Directionality rather than passed down, since raw
  /// pointer positions are physical screen coordinates that Directionality
  /// does not reinterpret by itself.
  bool get _dragIsReversed => Directionality.of(context) == TextDirection.rtl;

  void _handleDragStart(DragStartDetails details) {
    _dragStartWidth = widget.startWidth;
    _dragStartX = details.globalPosition.dx;
    _liveWidth = widget.startWidth;
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    final startWidth = _dragStartWidth;
    if (startWidth == null) return;

    // Measured from where the pointer was at drag START, in GLOBAL
    // coordinates. (localPosition would be relative to this handle, which
    // moves as the column resizes, and starts out up to a handle-width
    // away from the edge - making the column jump on the first frame.)
    final movedX = details.globalPosition.dx - _dragStartX;
    final delta = _dragIsReversed ? -movedX : movedX;
    final newWidth = (startWidth + delta)
        .clamp(_minWidth, double.infinity)
        .toDouble();
    _liveWidth = newWidth;
    widget.onResize(newWidth);
  }

  void _handleDragEnd(DragEndDetails details) {
    if (_dragStartWidth == null) return;
    widget.onResizeEnd?.call(_liveWidth);
    _dragStartWidth = null;
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      onEnter: (_) => setState(() => _isHovering = true),
      onExit: (_) => setState(() => _isHovering = false),
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragStart: _handleDragStart,
        onHorizontalDragUpdate: _handleDragUpdate,
        onHorizontalDragEnd: _handleDragEnd,
        // A stray tap on the handle shouldn't fall through to the
        // header's own onTap (which toggles sort) - swallow it here.
        onTap: () {},
        // Double-tap: fit the column to its content (Excel's
        // double-click on a column border).
        onDoubleTap: widget.onAutoFit,
        child: SizedBox(
          width: 10,
          child: Center(
            child: Container(
              width: (_isHovering || _dragStartWidth != null) ? 2 : 1,
              color: (_isHovering || _dragStartWidth != null)
                  ? Colors.blue.shade400
                  : Colors.transparent,
            ),
          ),
        ),
      ),
    );
  }
}

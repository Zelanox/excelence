import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../../../app/app_text.dart';
import 'package:flutter/services.dart';
import 'package:two_dimensional_scrollables/two_dimensional_scrollables.dart';

import '../../controllers/spreadsheet_controller.dart';
import '../../controllers/viewport_controller.dart';
import '../../fonts/font_catalog.dart';
import '../../models/cell_position.dart';
import '../../models/cell_number_formatter.dart';
import '../../models/sheet_model.dart';
import '../../models/text_style_spec.dart';
import '../actions/text_format_actions.dart';
import '../column_naming.dart';
import 'grid_cell.dart';
import 'grid_column_header.dart';
import 'grid_row_header.dart';
import 'vertical_scroll_strip.dart';

/// The scrollable grid of column headers, row headers, and cells.
///
/// Built on [TableView.builder] (from the two_dimensional_scrollables
/// package), which builds and lays out only the cells actually visible
/// in the viewport - a real spreadsheet can have thousands of rows, and
/// the previous plain-[Table] implementation built every single cell
/// widget on every rebuild regardless of what was on screen, which is
/// what actually caused the lag on larger sheets (a full-table rebuild
/// on every keystroke while searching, for instance). pinnedRowCount/
/// pinnedColumnCount keep the header row and row-number column fixed in
/// place while the body scrolls underneath, matching the old dual-
/// [SingleChildScrollView] behavior but without hand-syncing two scroll
/// positions.
///
/// This widget holds NO state describing what's selected, being edited,
/// or what any cell contains - all of that lives in the controllers and
/// is read fresh by [GridCell] itself. This widget's only job is layout
/// AND keyboard navigation: arrow keys move viewportController.selection
/// when no cell is being edited. This is the one place that legitimately
/// needs to know about the whole grid (individual GridCells deliberately
/// don't know about their neighbors), so navigation lives here rather
/// than being duplicated per-cell.
///
/// While a cell IS being edited, this widget's key handler steps aside
/// (returns "ignored") so the active GridCell's own TextField keeps
/// normal text-editing keyboard behavior (arrow keys move the text
/// cursor, not the selection).
class SpreadsheetGrid extends StatefulWidget {
  const SpreadsheetGrid({
    super.key,
    required this.spreadsheetController,
    required this.viewportController,
  });

  final SpreadsheetController spreadsheetController;
  final ViewportController viewportController;

  static const double columnWidth = 100;
  static const double rowHeight = SheetModel.defaultRowHeight;
  static const double headerSize = 40;
  static const double addHandleSize = 20.0;

  /// Width of the always-visible vertical scroll strip (see
  /// VerticalScrollStrip), which sits beside the table.
  static const double scrollStripWidth = 14.0;

  @override
  State<SpreadsheetGrid> createState() => _SpreadsheetGridState();
}

class _SpreadsheetGridState extends State<SpreadsheetGrid>
    with SingleTickerProviderStateMixin {
  static const double _autoScrollEdgeSize = 56;
  static const double _autoScrollMaxSpeed = 900;

  final FocusNode _gridFocusNode = FocusNode(debugLabel: 'SpreadsheetGrid');

  // TableView's own scroll controllers - kept here (rather than inside
  // ViewportController, which has no Flutter widget lifecycle of its
  // own) so they can be properly disposed. Their listeners mirror
  // real scroll position INTO viewportController.viewport.scrollX/Y,
  // which is what getVisibleRange/ensureVisible read - keeping
  // TableView as the single source of truth for "what's actually
  // scrolled to" rather than letting two representations drift apart.
  final ScrollController _verticalController = ScrollController();
  final ScrollController _horizontalController = ScrollController();
  final GlobalKey _tableViewKey = GlobalKey();

  // Whether a column header is currently mid-rename (its own inline
  // TextField is showing and owns keyboard input). Column-header renaming
  // is tracked entirely inside GridColumnHeader's State, not in
  // viewportController.isEditing (that flag is cell-editing only), so the
  // grid needs its own signal here to avoid stealing focus back from the
  // header's TextField - which previously caused renames to fail and
  // keystrokes to fall through to whatever cell was selected instead.
  bool _isRenamingHeader = false;

  void _setRenamingHeader(bool value) {
    if (_isRenamingHeader != value) {
      setState(() {
        _isRenamingHeader = value;
      });
    }
  }

  // True while a drag-range selection gesture is in progress (mouse down
  // and moving across cells). Purely a local interaction flag for THIS
  // gesture - it does not describe spreadsheet state, so it stays local
  // rather than living in a controller. The actual selection range it
  // produces is written to viewportController as the drag happens, which
  // IS the shared state other widgets (GridCell) read from.
  bool _isDragging = false;
  int? _dragAnchorRow;
  double? _dragAnchorLocalY;
  double? _dragAnchorGlobalY;
  double? _dragAnchorScrollY;
  Offset? _dragGlobalPosition;
  late final Ticker _dragAutoScrollTicker;
  Duration _lastAutoScrollElapsed = Duration.zero;

  // True while the actively-editing cell's in-progress text is a formula
  // (starts with "="). Reported UP from the editing GridCell (which is
  // the only widget that actually knows its own live, uncommitted text),
  // via onFormulaEditingChanged. While true, a plain click on another
  // cell means "insert a reference to that cell into the formula" rather
  // than the normal "commit and select that cell" - so this flag changes
  // what GridCell.onTap does grid-wide, not just the editing cell.
  bool _isEditingFormula = false;

  // Carries a clicked cell's reference text (e.g. "B3") DOWN to whichever
  // GridCell is actively editing, so it can splice that text into its own
  // TextField at the current cursor position. Owned by the grid (the only
  // widget that knows about every cell), listened to by the editing cell
  // only. Set back to null immediately after being read/consumed.
  final ValueNotifier<String?> _formulaReferenceToInsert = ValueNotifier(null);

  // True while a REFERENCE-RANGE drag is in progress (dragging across
  // cells during formula editing to build e.g. "B1:B3", as opposed to
  // _isDragging which is for normal cell-range selection). These are
  // deliberately separate flags/handlers rather than reusing the normal
  // drag-selection path, since the two have completely different
  // endpoints: normal dragging writes to viewportController.selection
  // live; a reference-range drag only produces a reference STRING, and
  // only inserts it into the editing cell's text once the drag ends.
  bool _isDraggingReferenceRange = false;

  // The start/end cells of an in-progress reference-range drag, exposed
  // as a single ValueNotifier so GridCell can show a live highlight over
  // the spanned cells without the grid needing setState() on every
  // pointer-move (which would rebuild the whole Table unnecessarily).
  final ValueNotifier<({CellPosition? start, CellPosition? end})>
  _referenceRangeDrag = ValueNotifier((start: null, end: null));

  // The active sheet's RTL flag as of the last build, or null before the
  // first build has happened at all. Compared against the CURRENT sheet's
  // isRtl on every build (see the AnimatedBuilder in build() below) purely
  // to detect a CHANGE (a toggle), not to read current direction - every
  // other RTL-aware piece of this file reads sheet.isRtl directly, fresh,
  // rather than through this field. Needed because flipping direction
  // moves which table-index holds column 0 (see
  // _dataColumnForTableColumn) without changing the TableView's overall
  // scroll range/shape at all - so nothing about TableView's own layout
  // naturally triggers a scroll jump on a pure content swap like this;
  // only reacting to the flag actually changing does.
  bool? _lastKnownRtl;

  @override
  void initState() {
    super.initState();
    _dragAutoScrollTicker = createTicker(_autoScrollDrag);
  }

  /// Snaps horizontal scroll to the edge where the sheet "starts" after a
  /// direction change (or on first build): offset 0 for LTR, and the far
  /// end (maxScrollExtent) for RTL, where the row-number column and column
  /// 0 live at the last table indices.
  ///
  /// Only matters when the sheet is WIDER than the viewport. When it is
  /// narrower, maxScrollExtent is 0 and this is a harmless no-op - the
  /// right-anchoring in that case is done by layout (see the Align +
  /// SizedBox wrapper in build()), not by scrolling.
  ///
  /// Two nested post-frame callbacks: the RTL wrapper's width can itself
  /// change in the frame that toggles direction, so the scroll extent
  /// needs one full frame to settle before maxScrollExtent is trustworthy.
  void _snapScrollToDirectionStart(bool isRtl) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_horizontalController.hasClients) {
          return;
        }
        final target = isRtl
            ? _horizontalController.position.maxScrollExtent
            : 0.0;
        _horizontalController.jumpTo(target);
        widget.viewportController.setScroll(
          x: target,
          y: widget.viewportController.viewport.scrollY,
        );
      });
    });
  }

  @override
  void dispose() {
    _dragAutoScrollTicker.dispose();
    _verticalController.dispose();
    _horizontalController.dispose();
    _gridFocusNode.dispose();
    _formulaReferenceToInsert.dispose();
    _referenceRangeDrag.dispose();
    super.dispose();
  }

  void _handleFormulaEditingChanged(bool isFormula) {
    if (_isEditingFormula != isFormula) {
      setState(() {
        _isEditingFormula = isFormula;
      });
    }
  }

  void _handleDragStart(
    int row,
    int column,
    Offset localPosition,
    Offset globalPosition,
  ) {
    if (widget.viewportController.isEditing) {
      return;
    }
    _isDragging = true;
    widget.viewportController.startSelectionAt(row, column);
    _setDragAnchor(row, localPosition.dy, globalPosition);
    _handleDragUpdate(globalPosition);
    _gridFocusNode.requestFocus();
  }

  void _handleDragEnter(int row, int column) {
    if (!_isDragging) {
      return;
    }
    widget.viewportController.extendSelectionTo(row, column);
  }

  void _handleDragEnd() {
    _isDragging = false;
    _finishDragTracking();
  }

  void _handleTouchRangeDragStart(
    int row,
    int column,
    Offset localPosition,
    Offset globalPosition,
  ) {
    if (widget.viewportController.isEditing && !_isEditingFormula) {
      return;
    }

    if (_isEditingFormula) {
      _handleReferenceRangeDragStart(
        row,
        column,
        localPosition,
        globalPosition,
      );
    } else {
      _handleDragStart(row, column, localPosition, globalPosition);
    }
  }

  void _handleTouchRangeDragUpdate(Offset globalPosition) {
    _handleDragUpdate(globalPosition);
  }

  void _handleDragUpdate(Offset globalPosition) {
    if (!_isDragging && !_isDraggingReferenceRange) {
      return;
    }

    _dragGlobalPosition = globalPosition;
    _updateSelectionAtDragPointer(globalPosition);
    if (!_dragAutoScrollTicker.isActive) {
      _lastAutoScrollElapsed = Duration.zero;
      _dragAutoScrollTicker.start();
    }
  }

  void _setDragAnchor(int row, double localY, Offset globalPosition) {
    _dragAnchorRow = row;
    _dragAnchorLocalY = localY;
    _dragAnchorGlobalY = globalPosition.dy;
    _dragAnchorScrollY = _verticalController.hasClients
        ? _verticalController.offset
        : 0;
  }

  void _updateSelectionAtDragPointer(Offset globalPosition) {
    final position = _cellPositionAt(globalPosition);
    if (position == null) {
      return;
    }
    if (_isDraggingReferenceRange) {
      _handleReferenceRangeDragEnter(position.row, position.column);
    } else {
      _handleDragEnter(position.row, position.column);
    }
  }

  void _finishDragTracking() {
    if (_dragAutoScrollTicker.isActive) {
      _dragAutoScrollTicker.stop();
    }
    _dragGlobalPosition = null;
    _dragAnchorRow = null;
    _dragAnchorLocalY = null;
    _dragAnchorGlobalY = null;
    _dragAnchorScrollY = null;
  }

  void _autoScrollDrag(Duration elapsed) {
    if ((!_isDragging && !_isDraggingReferenceRange) ||
        _dragGlobalPosition == null ||
        !_verticalController.hasClients ||
        !_horizontalController.hasClients) {
      _dragAutoScrollTicker.stop();
      return;
    }

    final table = _tableViewKey.currentContext?.findRenderObject();
    if (table is! RenderBox || !table.hasSize) {
      _dragAutoScrollTicker.stop();
      return;
    }

    final delta = elapsed - _lastAutoScrollElapsed;
    _lastAutoScrollElapsed = elapsed;
    if (delta <= Duration.zero) {
      return;
    }

    final local = table.globalToLocal(_dragGlobalPosition!);
    final isRtl =
        widget.spreadsheetController.spreadsheet?.activeSheet.isRtl ?? false;
    final verticalVelocity = _edgeScrollVelocity(
      local.dy,
      SpreadsheetGrid.headerSize,
      table.size.height,
    );
    final horizontalVelocity = _edgeScrollVelocity(
      local.dx,
      isRtl ? 0 : SpreadsheetGrid.headerSize,
      table.size.width,
    );
    final seconds = delta.inMicroseconds / Duration.microsecondsPerSecond;
    final oldX = _horizontalController.offset;
    final oldY = _verticalController.offset;
    final newX = (oldX + horizontalVelocity * seconds)
        .clamp(0, _horizontalController.position.maxScrollExtent)
        .toDouble();
    final newY = (oldY + verticalVelocity * seconds)
        .clamp(0, _verticalController.position.maxScrollExtent)
        .toDouble();

    if (newX == oldX && newY == oldY) {
      _dragAutoScrollTicker.stop();
      return;
    }

    if (newX != oldX) {
      _horizontalController.jumpTo(newX);
    }
    if (newY != oldY) {
      _verticalController.jumpTo(newY);
    }
    _updateSelectionAtDragPointer(_dragGlobalPosition!);
  }

  double _edgeScrollVelocity(double position, double start, double end) {
    if (end <= start) {
      return 0;
    }

    if (position < start + _autoScrollEdgeSize) {
      final intensity = ((start + _autoScrollEdgeSize - position) /
              _autoScrollEdgeSize)
          .clamp(0, 1);
      return -_autoScrollMaxSpeed * intensity.toDouble();
    }
    if (position > end - _autoScrollEdgeSize) {
      final intensity = ((position - (end - _autoScrollEdgeSize)) /
              _autoScrollEdgeSize)
          .clamp(0, 1);
      return _autoScrollMaxSpeed * intensity.toDouble();
    }
    return 0;
  }

  void _handleTouchRangeDragEnd() {
    if (_isDraggingReferenceRange) {
      _handleReferenceRangeDragEnd();
    } else {
      _handleDragEnd();
    }
  }

  CellPosition? _cellPositionAt(Offset globalPosition) {
    final sheet = widget.spreadsheetController.spreadsheet?.activeSheet;
    final renderObject = _tableViewKey.currentContext?.findRenderObject();
    if (sheet == null || renderObject is! RenderBox || !renderObject.hasSize) {
      return null;
    }

    final local = renderObject.globalToLocal(globalPosition);
    final anchorRow = _dragAnchorRow;
    final anchorLocalY = _dragAnchorLocalY;
    final anchorGlobalY = _dragAnchorGlobalY;
    final anchorScrollY = _dragAnchorScrollY;
    if (anchorRow == null ||
        anchorLocalY == null ||
        anchorGlobalY == null ||
        anchorScrollY == null) {
      return null;
    }

    final currentScrollY = _verticalController.hasClients
        ? _verticalController.offset
        : 0;
    var rowOffset =
        anchorLocalY +
        globalPosition.dy -
        anchorGlobalY +
        currentScrollY -
        anchorScrollY;
    var row = anchorRow;

    while (rowOffset < 0 && row > 0) {
      row--;
      rowOffset += sheet.rowHeightForViewRow(
        row,
        defaultHeight: SpreadsheetGrid.rowHeight,
      );
    }
    while (row < sheet.rows.length) {
      final rowHeight = sheet.rowHeightForViewRow(
        row,
        defaultHeight: SpreadsheetGrid.rowHeight,
      );
      if (rowOffset < rowHeight) {
        break;
      }
      rowOffset -= rowHeight;
      row++;
    }
    row = row.clamp(0, sheet.rows.length - 1).toInt();

    final column = _dataColumnAt(local.dx, sheet.isRtl, clampToData: true);
    return column == null ? null : CellPosition(row: row, column: column);
  }

  int? _dataColumnAt(
    double localX,
    bool isRtl, {
    bool clampToData = false,
  }) {
    final horizontalOffset = _horizontalController.hasClients
        ? _horizontalController.offset
        : 0.0;
    final dataWidth = _totalDataColumnsWidth();
    if (dataWidth <= 0) {
      return null;
    }

    if (!isRtl) {
      var remaining = localX - SpreadsheetGrid.headerSize + horizontalOffset;
      if (clampToData) {
        remaining = remaining.clamp(0, dataWidth - 0.001).toDouble();
      }
      for (var column = 0; column < _currentColumnCount(); column++) {
        final width = _columnWidth(column);
        if (remaining < width) {
          return remaining < 0 ? null : column;
        }
        remaining -= width;
      }
      return null;
    }

    var remaining = localX + horizontalOffset - SpreadsheetGrid.addHandleSize;
    if (clampToData) {
      remaining = remaining.clamp(0, dataWidth - 0.001).toDouble();
    }
    for (
      var tableColumn = 1;
      tableColumn <= _currentColumnCount();
      tableColumn++
    ) {
      final column = _dataColumnForTableColumn(tableColumn, isRtl: true)!;
      final width = _columnWidth(column);
      if (remaining < width) {
        return remaining < 0 ? null : column;
      }
      remaining -= width;
    }
    return null;
  }

  String _referenceFor(int row, int column) {
    // A reference names a cell of the DATA (A1 = first row of the data), so
    // a row of the grid as shown is converted to the data row it really is -
    // otherwise clicking a cell while writing a formula under a sort or
    // filter would insert the wrong cell's name.
    final sheet = widget.spreadsheetController.spreadsheet?.activeSheet;
    if (sheet != null && row >= 0 && row < sheet.rows.length) {
      row = sheet.sourceRowOf(row);
    }

    return '${columnLetterName(column)}${row + 1}';
  }

  String _rangeReferenceFor(CellPosition start, CellPosition end) {
    final startRef = _referenceFor(start.row, start.column);
    if (start.row == end.row && start.column == end.column) {
      // A "drag" that never actually left the starting cell is just a
      // single-cell reference, not a degenerate "B1:B1" range.
      return startRef;
    }
    final endRef = _referenceFor(end.row, end.column);
    return '$startRef:$endRef';
  }

  void _handleReferenceRangeDragStart(
    int row,
    int column,
    Offset localPosition,
    Offset globalPosition,
  ) {
    _isDraggingReferenceRange = true;
    final position = CellPosition(row: row, column: column);
    _referenceRangeDrag.value = (start: position, end: position);
    _setDragAnchor(row, localPosition.dy, globalPosition);
    _handleDragUpdate(globalPosition);
  }

  void _handleReferenceRangeDragEnter(int row, int column) {
    if (!_isDraggingReferenceRange) {
      return;
    }
    final start = _referenceRangeDrag.value.start;
    if (start == null) {
      return;
    }
    _referenceRangeDrag.value = (
      start: start,
      end: CellPosition(row: row, column: column),
    );
  }

  void _handleReferenceRangeDragEnd() {
    if (!_isDraggingReferenceRange) {
      return;
    }
    _isDraggingReferenceRange = false;
    _finishDragTracking();

    final start = _referenceRangeDrag.value.start;
    final end = _referenceRangeDrag.value.end;
    _referenceRangeDrag.value = (start: null, end: null);

    if (start == null || end == null) {
      return;
    }
    _formulaReferenceToInsert.value = _rangeReferenceFor(start, end);
  }

  void _handleCellTapDuringFormulaEdit(int row, int column) {
    _formulaReferenceToInsert.value = _referenceFor(row, column);
  }

  /// Generates a column name that doesn't collide with any header already
  /// present on the active sheet - "Column A", "Column B", etc. Mirrors
  /// the same collision-avoidance approach used elsewhere for
  /// auto-generated column names.
  String _nextColumnName() {
    final headers =
        widget.spreadsheetController.spreadsheet?.activeSheet.headers ??
        const <String>[];
    final existing = headers.toSet();

    var index = headers.length;
    String candidate;
    do {
      candidate = 'Column ${columnLetterName(index)}';
      index++;
    } while (existing.contains(candidate));

    return candidate;
  }

  Future<void> _appendColumn() async {
    final name = _nextColumnName();
    try {
      await widget.spreadsheetController.insertColumn(
        name: name,
        index: _currentColumnCount(),
      );
      _refreshSheetBounds();
    } catch (error) {
      _showError('Failed to insert column: $error');
    }
  }

  Future<void> _appendRow() async {
    try {
      await widget.spreadsheetController.insertRow(index: _currentRowCount());
      _refreshSheetBounds();
    } catch (error) {
      _showError('Failed to insert row: $error');
    }
  }

  int _currentRowCount() {
    return widget.spreadsheetController.spreadsheet?.activeSheet.rows.length ??
        0;
  }

  int _currentColumnCount() {
    final sheet = widget.spreadsheetController.spreadsheet?.activeSheet;
    if (sheet == null || sheet.rows.isEmpty) {
      return 0;
    }
    return sheet.rows
        .map((row) => row.cells.length)
        .fold<int>(0, (max, length) => length > max ? length : max);
  }

  /// This column's current width - its explicitly-set width from
  /// SheetModel.columnWidths (keyed by real header name) if it has one,
  /// otherwise the flat default. [column] is a sheet column index (0-
  /// based data column, NOT a TableView index - callers already subtract
  /// the pinned row-header column before calling this).
  double _columnWidth(int column) {
    final sheet = widget.spreadsheetController.spreadsheet?.activeSheet;
    if (sheet == null) {
      return SpreadsheetGrid.columnWidth;
    }
    if (column < 0 || column >= sheet.headers.length) {
      return SpreadsheetGrid.columnWidth;
    }
    final name = sheet.headers[column];
    return sheet.columnWidths[name] ?? SpreadsheetGrid.columnWidth;
  }

  /// Table-index of the row-number column: 0 (far left) in LTR, and the
  /// LAST index (far right) in RTL.
  int _rowNumberTableColumn({required bool isRtl}) =>
      isRtl ? _currentColumnCount() + 1 : 0;

  /// Table-index of the append-column "+" slot: the last index (far
  /// right) in LTR, and index 0 (far left) in RTL. It always sits past
  /// the LOGICAL end of the sheet, which is on the left in RTL.
  int _appendTableColumn({required bool isRtl}) =>
      isRtl ? 0 : _currentColumnCount() + 1;

  /// Total width of every table column: row-number gutter + all data
  /// columns + append handle. Direction-independent.
  double _totalTableWidth() =>
      SpreadsheetGrid.headerSize +
      _totalDataColumnsWidth() +
      SpreadsheetGrid.addHandleSize;

  /// Maps a TableView column index (0-based over the WHOLE table,
  /// including the row-number and append slots) to the sheet/data column
  /// index (0-based over just the real columns).
  ///
  /// TableView never auto-reverses from ambient Directionality, so RTL is
  /// done by explicit index mapping. Physical layout, left to right:
  ///   LTR: [rowNumber] [col0 .. colN-1] [append]
  ///   RTL: [append] [colN-1 .. col0] [rowNumber]
  /// The data slots are always table indices 1..columnCount; only their
  /// contents reverse, and the row-number/append slots swap ends (see
  /// _rowNumberTableColumn / _appendTableColumn).
  ///
  /// Returns null for a table index that isn't a real data column.
  int? _dataColumnForTableColumn(int tableColumn, {required bool isRtl}) {
    final columnCount = _currentColumnCount();

    if (tableColumn < 1 || tableColumn > columnCount) {
      return null;
    }

    if (isRtl) {
      return columnCount - tableColumn;
    }

    return tableColumn - 1;
  }

  /// The inverse of [_dataColumnForTableColumn]: given a real sheet/data
  /// column index, returns the TableView column index it renders at in
  /// the current direction. Used wherever code needs to go the other
  /// way - e.g. ensureVisible scrolling to a specific data column.
  int _tableColumnForDataColumn(int dataColumn, {required bool isRtl}) {
    final columnCount = _currentColumnCount();

    if (isRtl) {
      return columnCount - dataColumn;
    }

    return dataColumn + 1;
  }

  /// The total width of all real data columns (sum of every column's
  /// width, in any order - direction-independent since sum doesn't care
  /// about order). Used by the append-row handle's spanWidth, which
  /// needs the full row width regardless of which side is which.
  double _totalDataColumnsWidth() {
    double total = 0;
    for (int i = 0; i < _currentColumnCount(); i++) {
      total += _columnWidth(i);
    }
    return total;
  }

  /// The x-offset of data column [dataColumn]'s VISUAL left edge - the
  /// sum of every table-rendered column preceding it, in actual
  /// left-to-right screen order. NOT the same as summing sheet/data
  /// column widths in logical order: in RTL, column 0 (the true first
  /// column) renders at the rightmost position, so its preceding
  /// columns on screen are the ones with HIGHER data-column indices, not
  /// lower ones. Used by ensureVisible, which needs actual screen
  /// position to compute correct scroll offsets - selection state
  /// (ViewportController) always deals in logical data-column indices,
  /// so this is the seam that converts to screen space.
  double _visualColumnLeft(int dataColumn, {required bool isRtl}) {
    final tableColumn = _tableColumnForDataColumn(dataColumn, isRtl: isRtl);
    // LTR: the row-number column is pinned, so scroll-space starts right
    // after it (0). RTL: nothing is pinned horizontally, so scroll-space
    // includes the leading append slot on the far left.
    double left = isRtl ? SpreadsheetGrid.addHandleSize : 0;
    for (int t = 1; t < tableColumn; t++) {
      final data = _dataColumnForTableColumn(t, isRtl: isRtl);
      if (data != null) {
        left += _columnWidth(data);
      }
    }
    return left;
  }

  /// Applies a live width delta to [column] while its resize handle is
  /// being dragged (see GridColumnHeader/_ResizeHandle) - updates local
  /// state only, every drag-move frame, so the column visibly follows
  /// the pointer. No backend call here; see _handleColumnResizeEnd for
  /// the one-time persist.
  void _handleColumnResize(int column, double newWidth) {
    final sheet = widget.spreadsheetController.spreadsheet?.activeSheet;
    if (sheet == null || column < 0 || column >= sheet.headers.length) {
      return;
    }
    final name = sheet.headers[column];
    widget.spreadsheetController.setColumnWidthLocal(
      name: name,
      width: newWidth,
    );
  }

  /// Persists [column]'s final width once its resize drag ends -
  /// deliberately fire-once here rather than on every _handleColumnResize
  /// call, matching the "fire-once-on-release" shape used elsewhere for
  /// continuous-gesture-driven backend writes rather than a request per
  /// pointer-move frame.
  void _handleColumnResizeEnd(int column, double finalWidth) {
    final sheet = widget.spreadsheetController.spreadsheet?.activeSheet;
    if (sheet == null || column < 0 || column >= sheet.headers.length) {
      return;
    }
    final name = sheet.headers[column];
    widget.spreadsheetController.setColumnWidth(name: name, width: finalWidth);
  }

  // --- Fit column to content (double-tap on a column's resize handle) ---

  /// Room added around the widest text so a "fitted" column doesn't clip
  /// or ellipsize it: the cell's own horizontal padding plus a margin.
  static const double _fitPadding = 20;
  static const double _fitMinWidth = 48;
  static const double _fitMaxWidth = 600;

  /// How many of the longest cells (by character count) are actually
  /// measured. Measuring every cell of a big sheet would be slow, and the
  /// widest cell is almost always among the longest strings.
  static const int _fitCandidateCount = 40;

  /// Sizes [column] to fit its widest content - Excel's double-click on a
  /// column border - applies it immediately and saves it like a manual
  /// resize (local update now, one backend write).
  void _handleColumnAutoFit(int column) {
    final sheet = widget.spreadsheetController.spreadsheet?.activeSheet;
    if (sheet == null || column < 0 || column >= sheet.headers.length) {
      return;
    }

    final name = sheet.headers[column];
    final width = _fitColumnWidth(sheet, column);

    widget.spreadsheetController.setColumnWidthLocal(name: name, width: width);
    widget.spreadsheetController.setColumnWidth(name: name, width: width);
  }

  /// The width that fits the header and the widest cell text of [column],
  /// measured with each cell's real style (bold, size, family), so a
  /// column of large or bold text fits properly.
  double _fitColumnWidth(SheetModel sheet, int column) {
    double measure(String text, TextStyle style) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();
      final width = painter.width;
      painter.dispose();
      return width;
    }

    // The header: its text (same style the header draws with) plus room
    // for the sort arrow.
    var widest =
        measure(
          sheet.headers[column],
          const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
        ) +
        16;

    // Keep the longest few cells, ascending by length so the shortest of
    // them is always first and cheap to compare against.
    final longest = <(String, TextStyleSpec)>[];

    int byLength((String, TextStyleSpec) a, (String, TextStyleSpec) b) =>
        a.$1.length.compareTo(b.$1.length);

    for (final row in sheet.allRows) {
      if (column >= row.cells.length) {
        continue;
      }

      final cell = row.cells[column];
      final style = cell.style.mergedOver(sheet.textDefaults);
      final text = formatCellValue(cell.value, style.numberFormat);

      if (text.isEmpty) {
        continue;
      }

      if (longest.length < _fitCandidateCount) {
        longest.add((text, style));
        longest.sort(byLength);
      } else if (text.length > longest.first.$1.length) {
        longest[0] = (text, style);
        longest.sort(byLength);
      }
    }

    for (final (text, style) in longest) {
      final textStyle = resolveCellTextStyle(style);
      final width = measure(text, textStyle);

      if (width > widest) {
        widest = width;
      }
    }

    return (widest + _fitPadding).clamp(_fitMinWidth, _fitMaxWidth).toDouble();
  }

  void _refreshSheetBounds() {
    final sheet = widget.spreadsheetController.spreadsheet?.activeSheet;
    if (sheet == null) {
      return;
    }
    widget.viewportController.setSheetBounds(
      rowCount: sheet.rows.length,
      columnCount: sheet.rows.isEmpty ? 0 : sheet.rows.first.cells.length,
    );
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _handleCopy({required bool andClear}) async {
    await widget.spreadsheetController.copySelection(
      widget.viewportController.selection,
    );
    if (andClear) {
      widget.spreadsheetController.clearSelection(
        widget.viewportController.selection,
      );
    }
  }

  Future<void> _handlePaste() async {
    final clipboardData = await Clipboard.getData(Clipboard.kTextPlain);
    final text = clipboardData?.text;
    if (text == null) {
      return;
    }
    final selection = widget.viewportController.selection;
    final targetRow = selection.startRow <= selection.endRow
        ? selection.startRow
        : selection.endRow;
    final targetColumn = selection.startColumn <= selection.endColumn
        ? selection.startColumn
        : selection.endColumn;

    await widget.spreadsheetController.pasteClipboard(
      row: targetRow,
      column: targetColumn,
      clipboardText: text,
    );
  }

  void _startEditingWithCharacter(String character) {
    widget.viewportController.startEditing(
      replaceInitialValue: true,
      initialValue: character,
    );
  }

  /// After keyboard navigation moves the selection, scrolls TableView
  /// (if needed) so the newly-selected cell is fully visible. With the
  /// old non-virtualized Table this was unnecessary - every cell always
  /// existed on screen somewhere. With TableView.builder, a cell outside
  /// the current viewport isn't built at all, so navigating to it
  /// without this would move the selection "off-screen" invisibly.
  void _ensureSelectionVisible() {
    if (!_verticalController.hasClients || !_horizontalController.hasClients) {
      return;
    }

    final selection = widget.viewportController.selection;

    // Sync the controller's notion of current scroll position from the
    // real ScrollControllers right before computing anything - this is
    // the one place that needs it, rather than keeping it continuously
    // live via a scroll listener (which would notifyListeners() on
    // every scroll frame and rebuild every visible GridCell for no
    // reason, since nothing else reads scrollX/scrollY continuously).
    widget.viewportController.setScroll(
      x: _horizontalController.offset,
      y: _verticalController.offset,
    );

    final fullSize = (context.findRenderObject() as RenderBox?)?.size;
    if (fullSize == null) return;

    // The scroll strip takes its own slice of the width beside the table,
    // so the table's real viewport is that much narrower than this box.
    final viewportSize = Size(
      (fullSize.width - SpreadsheetGrid.scrollStripWidth)
          .clamp(0, fullSize.width)
          .toDouble(),
      fullSize.height,
    );

    // Subtract the pinned header row/row-number column from the
    // available body size, since ensureVisible's math is in terms of
    // the scrollable body area only (row 0 / column 0 are always
    // visible regardless of scroll position).
    final isRtlForBody =
        widget.spreadsheetController.spreadsheet?.activeSheet.isRtl ?? false;
    // LTR: the pinned row-number column covers headerSize of the width.
    // RTL: no horizontal pinning, and a sheet narrower than the window is
    // capped to its own width (see build()), so the scrollable viewport
    // is min(window, total table width).
    final availableWidth = isRtlForBody
        ? (viewportSize.width < _totalTableWidth()
              ? viewportSize.width
              : _totalTableWidth())
        : (viewportSize.width - SpreadsheetGrid.headerSize)
              .clamp(0, viewportSize.width)
              .toDouble();
    final bodySize = Size(
      availableWidth,
      (viewportSize.height - SpreadsheetGrid.headerSize).clamp(
        0,
        viewportSize.height,
      ),
    );

    final isRtl =
        widget.spreadsheetController.spreadsheet?.activeSheet.isRtl ?? false;

    widget.viewportController.ensureVisible(
      row: selection.endRow,
      column: selection.endColumn,
      viewportSize: bodySize,
      columnLeft: (column) => _visualColumnLeft(column, isRtl: isRtl),
      columnWidth: _columnWidth,
      cellHeight: SpreadsheetGrid.rowHeight,
    );

    final target = widget.viewportController.viewport;

    if (target.scrollX != _horizontalController.offset) {
      _horizontalController.jumpTo(
        target.scrollX.clamp(0, _horizontalController.position.maxScrollExtent),
      );
    }

    if (target.scrollY != _verticalController.offset) {
      _verticalController.jumpTo(
        target.scrollY.clamp(0, _verticalController.position.maxScrollExtent),
      );
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }

    // While a cell is being edited, its own TextField owns the keyboard
    // (for normal text-cursor movement) - don't intercept arrow keys here.
    // Same for a column header mid-rename - its TextField should get the
    // keystrokes, not trigger cell navigation/edit-start.
    if (widget.viewportController.isEditing || _isRenamingHeader) {
      return KeyEventResult.ignored;
    }

    final isCtrlOrCmd =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    final isShift = HardwareKeyboard.instance.isShiftPressed;
    final isRtl =
        widget.spreadsheetController.spreadsheet?.activeSheet.isRtl ?? false;

    if (isCtrlOrCmd) {
      switch (event.logicalKey) {
        case LogicalKeyboardKey.keyC:
          _handleCopy(andClear: false);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyX:
          _handleCopy(andClear: true);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyV:
          _handlePaste();
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyZ:
          if (isShift) {
            widget.spreadsheetController.redo();
          } else {
            widget.spreadsheetController.undo();
          }
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyY:
          widget.spreadsheetController.redo();
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyB:
          toggleTextFlag(
            spreadsheetController: widget.spreadsheetController,
            viewportController: widget.viewportController,
            field: TextStyleSpec.fieldBold,
          );
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyI:
          toggleTextFlag(
            spreadsheetController: widget.spreadsheetController,
            viewportController: widget.viewportController,
            field: TextStyleSpec.fieldItalic,
          );
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyU:
          toggleTextFlag(
            spreadsheetController: widget.spreadsheetController,
            viewportController: widget.viewportController,
            field: TextStyleSpec.fieldUnderline,
          );
          return KeyEventResult.handled;
        default:
          return KeyEventResult.ignored;
      }
    }

    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowLeft:
        // In RTL, the physical left arrow key moves toward HIGHER
        // logical column indices - column 0 renders on the right (see
        // _dataColumnForTableColumn), so pressing the key that points at
        // the physical left side should move deeper into later columns,
        // same as arrowRight would in LTR.
        if (isRtl) {
          widget.viewportController.moveRight();
        } else {
          widget.viewportController.moveLeft();
        }
        _ensureSelectionVisible();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowRight:
        if (isRtl) {
          widget.viewportController.moveLeft();
        } else {
          widget.viewportController.moveRight();
        }
        _ensureSelectionVisible();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowUp:
        widget.viewportController.moveUp();
        _ensureSelectionVisible();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowDown:
        widget.viewportController.moveDown();
        _ensureSelectionVisible();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.tab:
        // Tab follows LOGICAL order - next column, wrapping to the first
        // column of the next row - in both directions. In RTL, column 0
        // is the right-most column, so "next column" is the one to its
        // LEFT and a wrap lands back on the right edge of the row below:
        // exactly right-to-left, top-to-bottom, with no RTL special
        // case needed. (Only the ARROW keys need flipping, because they
        // are physical directions.) Shift+Tab walks it backwards.
        if (HardwareKeyboard.instance.isShiftPressed) {
          widget.viewportController.movePrevious();
        } else {
          widget.viewportController.moveNext();
        }
        _ensureSelectionVisible();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.enter:
        widget.viewportController.moveDown();
        _ensureSelectionVisible();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.delete:
      case LogicalKeyboardKey.backspace:
        widget.spreadsheetController.clearSelection(
          widget.viewportController.selection,
        );
        return KeyEventResult.handled;
      default:
        // Typing a plain printable character while a cell is selected
        // (but not yet editing) starts editing that cell, REPLACING its
        // existing content with what was typed - matching standard
        // spreadsheet behavior (Excel/Sheets). event.character is null
        // for non-printable/modifier keys, so those fall through here
        // harmlessly as ignored.
        final character = event.character;
        if (character != null &&
            character.isNotEmpty &&
            !HardwareKeyboard.instance.isAltPressed) {
          _startEditingWithCharacter(character);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _gridFocusNode,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: () {
          // Clicking anywhere in the grid area (including on a cell,
          // since GestureDetector allows bubbling for taps that a child
          // doesn't itself claim exclusively) returns keyboard focus to
          // the grid for arrow-key navigation, unless a cell is actively
          // being edited (in which case its own TextField should keep
          // focus - which it already has, since GridCell requests focus
          // itself when entering edit mode).
          if (!widget.viewportController.isEditing && !_isRenamingHeader) {
            _gridFocusNode.requestFocus();
          }
        },
        child: AnimatedBuilder(
          animation: widget.spreadsheetController,
          builder: (context, _) {
            final sheet = widget.spreadsheetController.spreadsheet?.activeSheet;

            if (sheet == null || sheet.rows.isEmpty) {
              return const Center(child: CircularProgressIndicator());
            }

            // Detect a direction change (see _lastKnownRtl's own doc for
            // why this needs to be an explicit change-check rather than
            // just reading sheet.isRtl) and snap scroll to the edge
            // where column 0 now renders. Also fires on the very FIRST
            // build (_lastKnownRtl starts null, so "null != sheet.isRtl"
            // is always true the first time) - harmless for an LTR first
            // sheet (jumps to offset 0, which is already where a fresh
            // ScrollController starts), and necessary for an RTL first
            // sheet: table-index 1 (where scroll position 0 naturally
            // lands) shows the LAST logical column, not column 0, so
            // opening an RTL document needs the same snap-to-start
            // treatment as an explicit toggle does.
            if (_lastKnownRtl != sheet.isRtl) {
              _snapScrollToDirectionStart(sheet.isRtl);
            }
            _lastKnownRtl = sheet.isRtl;

            final rowCount = sheet.rows.length;
            final columnCount = sheet.rows
                .map((row) => row.cells.length)
                .fold<int>(0, (max, length) => length > max ? length : max);

            if (columnCount == 0) {
              return const SizedBox.shrink();
            }

            // Table-index layout: row/column 0 is the pinned header
            // (column headers / row numbers); rows 1..rowCount and
            // columns 1..columnCount are real data, offset by one from
            // their sheet indices; the final row/column hosts the hover
            // "+" append affordance. pinnedRowCount/pinnedColumnCount
            // keep row 0 and column 0 fixed in place while the body
            // scrolls beneath them - TableView's built-in equivalent of
            // the old dual-SingleChildScrollView sync. addHandleSize is
            // a class-level static (see top of class) rather than local
            // here, since _snapScrollToDirectionStart also needs it.

            // Ambient Directionality does NOT reorder TableView's column
            // indices or move which side pinnedColumnCount pins to, so RTL
            // is done by explicit index mapping (see
            // _dataColumnForTableColumn / _rowNumberTableColumn /
            // _appendTableColumn). The Directionality wrapper still
            // matters for text alignment in cells/headers and the resize
            // handle's edge.

            final rowNumberColumn = _rowNumberTableColumn(isRtl: sheet.isRtl);
            final appendColumn = _appendTableColumn(isRtl: sheet.isRtl);

            // RTL: real Excel-style right-anchoring. The row-number
            // column sits at the LAST table index (far right) and is NOT
            // pinned (TableView can only pin leading columns), so it
            // scrolls with the data. When the sheet is narrower than the
            // window, the table is capped to its own width and aligned to
            // the RIGHT edge; when wider, it fills the window and scrolls
            // normally (snapped to the right end, see
            // _snapScrollToDirectionStart). LTR: full width, pinned
            // row-number column, aligned left - same as before.
            return Directionality(
              textDirection: sheet.isRtl
                  ? TextDirection.rtl
                  : TextDirection.ltr,
              // A Row of [grid | scroll strip]. Under the RTL Directionality
              // a Row lays its FIRST child out on the right, so the strip -
              // the last child - lands on the LEFT in RTL and the RIGHT in
              // LTR: always on the side opposite to where the data is
              // anchored, flipping with the sheet's direction for free.
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final maxWidth = constraints.maxWidth;
                        final totalWidth = _totalTableWidth();
                        final tableWidth = sheet.isRtl && totalWidth < maxWidth
                            ? totalWidth
                            : maxWidth;
                        return Align(
                          alignment: sheet.isRtl
                              ? Alignment.topRight
                              : Alignment.topLeft,
                          child: SizedBox(
                            width: tableWidth,
                            height: constraints.hasBoundedHeight
                                ? constraints.maxHeight
                                : null,
                            child: TableView.builder(
                              key: _tableViewKey,
                              pinnedRowCount: 1,
                              pinnedColumnCount: sheet.isRtl ? 0 : 1,
                              verticalDetails: ScrollableDetails.vertical(
                                controller: _verticalController,
                              ),
                              horizontalDetails: ScrollableDetails.horizontal(
                                controller: _horizontalController,
                              ),
                              rowCount: rowCount + 2,
                              columnCount: columnCount + 2,
                              rowBuilder: (int index) {
                                final extent = index == 0
                                    ? SpreadsheetGrid.headerSize
                                    : index == rowCount + 1
                                    ? SpreadsheetGrid.addHandleSize
                                    : sheet.rowHeightForViewRow(
                                        index - 1,
                                        defaultHeight:
                                            SpreadsheetGrid.rowHeight,
                                      );
                                return TableSpan(
                                  extent: FixedTableSpanExtent(extent),
                                );
                              },
                              columnBuilder: (int index) {
                                final extent = index == rowNumberColumn
                                    ? SpreadsheetGrid.headerSize
                                    : index == appendColumn
                                    ? SpreadsheetGrid.addHandleSize
                                    : _columnWidth(
                                        _dataColumnForTableColumn(
                                          index,
                                          isRtl: sheet.isRtl,
                                        )!,
                                      );
                                return TableSpan(
                                  extent: FixedTableSpanExtent(extent),
                                );
                              },
                              cellBuilder: (context, vicinity) {
                                final isHeaderRow = vicinity.row == 0;
                                final isHeaderColumn =
                                    vicinity.column == rowNumberColumn;
                                final isAppendRow =
                                    vicinity.row == rowCount + 1;
                                final isAppendColumn =
                                    vicinity.column == appendColumn;

                                // Corner cell: blank above the row-number column.
                                if (isHeaderRow && isHeaderColumn) {
                                  return const TableViewCell(
                                    child: SizedBox.shrink(),
                                  );
                                }

                                // Top-right corner: "+" to append a column.
                                if (isHeaderRow && isAppendColumn) {
                                  return TableViewCell(
                                    child: _HoverAddHandle(
                                      axis: Axis.horizontal,
                                      tooltip: sheet.isRtl
                                          ? 'Add column to the left'
                                          : 'Add column to the right',
                                      onTap: _appendColumn,
                                    ),
                                  );
                                }

                                // Column header row.
                                if (isHeaderRow) {
                                  final column = _dataColumnForTableColumn(
                                    vicinity.column,
                                    isRtl: sheet.isRtl,
                                  )!;
                                  return TableViewCell(
                                    child: GridColumnHeader(
                                      columnIndex: column,
                                      width: _columnWidth(column),
                                      spreadsheetController:
                                          widget.spreadsheetController,
                                      onRenamingChanged: _setRenamingHeader,
                                      onResize: (newWidth) =>
                                          _handleColumnResize(column, newWidth),
                                      onResizeEnd: (finalWidth) =>
                                          _handleColumnResizeEnd(
                                            column,
                                            finalWidth,
                                          ),
                                      onAutoFit: () =>
                                          _handleColumnAutoFit(column),
                                    ),
                                  );
                                }

                                // Bottom-left corner (below row numbers): blank filler.
                                if (isAppendRow && isHeaderColumn) {
                                  return const TableViewCell(
                                    child: SizedBox.shrink(),
                                  );
                                }

                                // Bottom-right corner: blank filler.
                                if (isAppendRow && isAppendColumn) {
                                  return const TableViewCell(
                                    child: SizedBox.shrink(),
                                  );
                                }

                                // Append-row bar: only the leftmost data-column slot
                                // actually renders the (visually full-width, via
                                // OverflowBox) handle - a TABLE-index check (always the
                                // physically leftmost slot), not a data-column check,
                                // since which rendered cell draws the bar is about
                                // screen position, not which sheet column that slot
                                // happens to show in the current direction.
                                if (isAppendRow) {
                                  final isLeftmostDataSlot =
                                      vicinity.column == 1;
                                  return TableViewCell(
                                    child: isLeftmostDataSlot
                                        ? _HoverAddHandle(
                                            axis: Axis.vertical,
                                            tooltip: appText(
                                              context,
                                              'Add row below',
                                            ),
                                            onTap: _appendRow,
                                            spanWidth: _totalDataColumnsWidth(),
                                          )
                                        : const SizedBox.shrink(),
                                  );
                                }

                                // Row-number header column.
                                if (isHeaderColumn) {
                                  final row = vicinity.row - 1;
                                  return TableViewCell(
                                    child: GridRowHeader(
                                      rowIndex: row,
                                      spreadsheetController:
                                          widget.spreadsheetController,
                                    ),
                                  );
                                }

                                // Append-column bar (to the right of real data, any
                                // row): blank filler, matching the old trailing column.
                                if (isAppendColumn) {
                                  return const TableViewCell(
                                    child: SizedBox.shrink(),
                                  );
                                }

                                // A real data cell.
                                final row = vicinity.row - 1;
                                final column = _dataColumnForTableColumn(
                                  vicinity.column,
                                  isRtl: sheet.isRtl,
                                )!;
                                return TableViewCell(
                                  child: GridCell(
                                    row: row,
                                    column: column,
                                    spreadsheetController:
                                        widget.spreadsheetController,
                                    viewportController:
                                        widget.viewportController,
                                    gridFocusNode: _gridFocusNode,
                                    onDragStart: _handleDragStart,
                                    onDragUpdate: _handleDragUpdate,
                                    onDragEnter: _handleDragEnter,
                                    onDragEnd: _handleDragEnd,
                                    enableTouchRangeSelection:
                                        Theme.of(context).platform ==
                                            TargetPlatform.android ||
                                        Theme.of(context).platform ==
                                            TargetPlatform.iOS,
                                    onTouchRangeDragStart:
                                        _handleTouchRangeDragStart,
                                    onTouchRangeDragUpdate:
                                        _handleTouchRangeDragUpdate,
                                    onTouchRangeDragEnd:
                                        _handleTouchRangeDragEnd,
                                    isFormulaReferencePickingActive:
                                        _isEditingFormula,
                                    onCellTapDuringFormulaEdit:
                                        _handleCellTapDuringFormulaEdit,
                                    onFormulaEditingChanged:
                                        _handleFormulaEditingChanged,
                                    formulaReferenceToInsert:
                                        _formulaReferenceToInsert,
                                    onReferenceRangeDragStart:
                                        _handleReferenceRangeDragStart,
                                    onReferenceRangeDragEnter:
                                        _handleReferenceRangeDragEnter,
                                    onReferenceRangeDragEnd:
                                        _handleReferenceRangeDragEnd,
                                    referenceRangeDrag: _referenceRangeDrag,
                                  ),
                                );
                              },
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  // Its own strip of the layout (not drawn over the
                  // cells), always visible. Redraws when rows are added or
                  // removed as well as when the grid scrolls.
                  VerticalScrollStrip(
                    controller: _verticalController,
                    refresh: widget.spreadsheetController,
                    width: SpreadsheetGrid.scrollStripWidth,
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// A slim "+" handle shown past the last column (or below the last row)
/// that appends a new column/row on tap - the Obsidian/Word-table style
/// insert affordance. Mostly invisible until hovered, at which point it
/// highlights and shows a tooltip explaining what it does.
///
/// For the row-append handle, [spanWidth] stretches the hoverable/visible
/// area across the full width of the data columns (matching the
/// reference screenshot, where the "+" row runs the width of the table)
/// even though the handle itself renders as a single Table cell - the
/// visible bar is drawn wider than its cell via a Stack + OverflowBox so
/// hovering anywhere along the bottom edge triggers it, not just the
/// leftmost cell.
class _HoverAddHandle extends StatefulWidget {
  const _HoverAddHandle({
    required this.axis,
    required this.tooltip,
    required this.onTap,
    this.spanWidth,
  });

  final Axis axis;
  final String tooltip;
  final VoidCallback onTap;

  /// For a horizontal (row-append) bar, the full width to visually span.
  /// Null for the vertical (column-append) handle, which only ever needs
  /// its own single cell's height.
  final double? spanWidth;

  @override
  State<_HoverAddHandle> createState() => _HoverAddHandleState();
}

class _HoverAddHandleState extends State<_HoverAddHandle> {
  bool _isHovered = false;

  void _setHovered(bool value) {
    if (_isHovered != value) {
      setState(() {
        _isHovered = value;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final highlightColor = Theme.of(context).colorScheme.primary;

    final bar = AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      color: _isHovered
          ? highlightColor.withValues(alpha: 0.12)
          : Colors.transparent,
      alignment: Alignment.center,
      child: _isHovered
          ? Icon(Icons.add, size: 14, color: highlightColor)
          : null,
    );

    final handle = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => _setHovered(true),
      onExit: (_) => _setHovered(false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Tooltip(
          message: widget.tooltip,
          waitDuration: const Duration(milliseconds: 300),
          child: bar,
        ),
      ),
    );

    if (widget.spanWidth == null) {
      return handle;
    }

    // Row-append handle: visually and interactively span the full table
    // width, not just this one Table cell, using an OverflowBox so the
    // hover/tap target matches the reference screenshot's full-width bar.
    return OverflowBox(
      minWidth: widget.spanWidth,
      maxWidth: widget.spanWidth,
      alignment: Alignment.centerLeft,
      child: handle,
    );
  }
}

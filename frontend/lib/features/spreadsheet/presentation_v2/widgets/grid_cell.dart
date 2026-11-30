import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../controllers/spreadsheet_controller.dart';
import '../../controllers/viewport_controller.dart';
import '../../fonts/font_catalog.dart';
import '../../models/cell_position.dart';
import '../../models/cell_number_formatter.dart';
import '../../models/selection_model.dart';
import '../../models/text_style_spec.dart';

/// A single spreadsheet cell.
///
/// This widget derives everything it SHOWS from [spreadsheetController]
/// and [viewportController] - the committed cell value, whether it's
/// selected, whether it's the active editing target. This is deliberate:
/// the long-term goal is real-time multi-user editing, where a cell's
/// appearance must be able to change because of a REMOTE user's action,
/// not just a local one. By deriving committed content from the
/// controllers, a future remote-update mechanism only has to update the
/// controller/model - every cell watching it updates automatically.
///
/// The one exception is the in-progress text of an active edit. While
/// typing, keystrokes are NOT sent to SpreadsheetController on every
/// character - only on commit (Enter/Tab/click-away) or discarded on
/// cancel (Escape). That in-progress buffer is genuinely local/transient
/// input state (comparable to an unsent chat message draft) and lives in
/// this widget's State via a TextEditingController. No other cell, and no
/// other user, needs to see it - only the committed value matters once
/// this cell stops being the one actively edited.
class GridCell extends StatefulWidget {
  const GridCell({
    super.key,
    required this.row,
    required this.column,
    required this.spreadsheetController,
    required this.viewportController,
    required this.gridFocusNode,
    this.onDragStart,
    this.onDragUpdate,
    this.onDragEnter,
    this.onDragEnd,
    this.enableTouchRangeSelection = false,
    this.onTouchRangeDragStart,
    this.onTouchRangeDragUpdate,
    this.onTouchRangeDragEnd,
    this.isFormulaReferencePickingActive = false,
    this.onCellTapDuringFormulaEdit,
    this.onFormulaEditingChanged,
    this.formulaReferenceToInsert,
    this.onReferenceRangeDragStart,
    this.onReferenceRangeDragEnter,
    this.onReferenceRangeDragEnd,
    required this.referenceRangeDrag,
  });

  final int row;
  final int column;
  final SpreadsheetController spreadsheetController;
  final ViewportController viewportController;

  /// The parent SpreadsheetGrid's FocusNode. Reclaimed by this cell after
  /// committing an edit (Enter/Tab), since committing moves selection and
  /// swaps this cell back to its non-editing (GestureDetector) form -
  /// without explicitly requesting it, keyboard focus would otherwise be
  /// left on the just-disposed TextField's focus node, leaving arrow-key
  /// navigation unresponsive until the user clicks or tabs manually.
  final FocusNode gridFocusNode;

  /// Called when a drag gesture begins on this cell (mouse-down + move).
  /// The grid uses this to start a range selection anchored here.
  final void Function(
    int row,
    int column,
    Offset localPosition,
    Offset globalPosition,
  )?
  onDragStart;

  final ValueChanged<Offset>? onDragUpdate;

  /// Called when the pointer enters this cell's bounds while a drag is in
  /// progress (regardless of which cell the drag started on). The grid
  /// uses this to extend the in-progress range selection to include this
  /// cell.
  final void Function(int row, int column)? onDragEnter;

  /// Called when the drag gesture ends (mouse-up) on this cell.
  final VoidCallback? onDragEnd;

  /// Touch devices use a long-press before dragging to select a range, so
  /// ordinary one-finger drags remain available for scrolling the grid.
  final bool enableTouchRangeSelection;
  final void Function(
    int row,
    int column,
    Offset localPosition,
    Offset globalPosition,
  )?
  onTouchRangeDragStart;
  final ValueChanged<Offset>? onTouchRangeDragUpdate;
  final VoidCallback? onTouchRangeDragEnd;

  /// True when SOME cell elsewhere in the grid is actively being edited
  /// with formula text (starting with "="). While true, a plain tap on
  /// THIS cell (when this cell is not itself the one being edited) means
  /// "insert my reference into that formula" rather than the normal
  /// "commit the other edit and select me".
  final bool isFormulaReferencePickingActive;

  /// Called when this cell is tapped while
  /// [isFormulaReferencePickingActive] is true and this cell is not
  /// itself being edited. The grid uses this to compute this cell's
  /// address (e.g. "B3") and route it to the editing cell.
  final void Function(int row, int column)? onCellTapDuringFormulaEdit;

  /// Called by the actively-editing cell whenever its own in-progress
  /// text transitions into or out of being a formula (starts with "=").
  /// The grid uses this to decide whether OTHER cells' taps should be
  /// treated as reference-picking.
  final void Function(bool isFormula)? onFormulaEditingChanged;

  /// Carries a clicked cell's reference text (e.g. "B3") down to whichever
  /// cell is actively editing, so it can splice that text into its own
  /// TextField. Only meaningful to the currently-editing cell - every
  /// other cell ignores it.
  final ValueNotifier<String?>? formulaReferenceToInsert;

  /// Called when a drag gesture begins on this cell WHILE
  /// [isFormulaReferencePickingActive] is true - the start of dragging
  /// out a range reference like "B1:B3", as opposed to [onDragStart]
  /// which is for normal cell-range selection outside of formula editing.
  final void Function(
    int row,
    int column,
    Offset localPosition,
    Offset globalPosition,
  )?
  onReferenceRangeDragStart;

  /// Called when the pointer enters this cell's bounds during an
  /// in-progress reference-range drag.
  final void Function(int row, int column)? onReferenceRangeDragEnter;

  /// Called when a reference-range drag ends (mouse-up). The grid builds
  /// the final "B1:B3"-style reference and routes it to the editing cell
  /// at this point - not live during the drag, since a range reference
  /// only makes sense as a complete whole.
  final VoidCallback? onReferenceRangeDragEnd;

  /// The start/end cells of an in-progress reference-range drag, so this
  /// cell can show a live highlight if it falls within the spanned range.
  /// Null start/end means no reference-range drag is in progress.
  final ValueNotifier<({CellPosition? start, CellPosition? end})>
  referenceRangeDrag;

  @override
  State<GridCell> createState() => _GridCellState();
}

class _GridCellState extends State<GridCell> {
  late final TextEditingController _textController;
  late final FocusNode _focusNode;
  bool _wasEditing = false;

  @override
  void initState() {
    super.initState();
    _textController = TextEditingController();
    // The Escape/Tab key handling lives directly on this FocusNode (via
    // onKeyEvent) rather than on a separate wrapping Focus widget. Per
    // Flutter's own guidance, a FocusNode should not be shared between
    // two different Focus-family widgets (they fight over managing it),
    // and an extra unlabeled Focus ancestor around the TextField was
    // creating a second, separate focus node in the tree - which is what
    // was causing requestFocus() calls to not reliably land primary
    // focus on the TextField's actual EditableText.
    _focusNode = FocusNode(onKeyEvent: _handleEditorKeyEvent);
    _focusNode.addListener(_handleFocusChange);
    _textController.addListener(_handleTextChanged);
  }

  KeyEventResult _handleEditorKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _cancel();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.tab) {
      // TextField/EditableText has its own built-in Tab handling (focus
      // traversal to the next widget) which would otherwise ALSO fire
      // alongside our own commit-and-move, causing a double move.
      // Returning "handled" here stops that built-in behavior from
      // running at all - we fully own Tab's meaning inside an editing
      // cell.
      _commitAndMoveByTab();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _handleFocusChange() {
    // Losing focus while this cell is the one being edited means the user
    // clicked elsewhere (another cell, outside the grid, etc.) without
    // pressing Enter/Tab first. Standard spreadsheet behavior is to
    // commit in that case, not silently discard the edit.
    //
    // EXCEPTION: while formula-reference-picking is active, clicking
    // another cell is meant to insert a reference, not commit/leave this
    // cell - so focus loss during that specific interaction must NOT
    // trigger a commit. _isPickingReferences (tracked via the last
    // reported isFormula state) tells us that.
    if (!_focusNode.hasFocus &&
        _isThisCellActive &&
        widget.viewportController.isEditing &&
        !_isFormula) {
      _commit();
    }
  }

  bool _isFormula = false;
  bool _isListeningForReferences = false;

  void _handleTextChanged() {
    final isFormulaNow = _textController.text.startsWith('=');
    if (isFormulaNow != _isFormula) {
      _isFormula = isFormulaNow;
      widget.onFormulaEditingChanged?.call(isFormulaNow);
    }
  }

  void _handleReferenceToInsert() {
    final reference = widget.formulaReferenceToInsert?.value;
    if (reference == null || reference.isEmpty) {
      return;
    }
    // Consume it immediately so it isn't re-applied on a future rebuild.
    widget.formulaReferenceToInsert!.value = null;

    final selection = _textController.selection;
    final text = _textController.text;
    final insertAt = selection.isValid ? selection.start : text.length;
    final newText = text.replaceRange(
      insertAt,
      selection.isValid ? selection.end : insertAt,
      reference,
    );
    _textController.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: insertAt + reference.length),
    );

    // Explicitly reclaim focus after inserting a reference. Something in
    // the tap-on-another-cell interaction is causing focus to end up
    // elsewhere even though this cell remains the one being edited; this
    // restores it so the caret and further typing keep working.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _isThisCellActive && widget.viewportController.isEditing) {
        _focusNode.requestFocus();
      }
    });
  }

  void _syncReferenceListener() {
    final shouldListen =
        _isThisCellActive &&
        widget.viewportController.isEditing &&
        widget.formulaReferenceToInsert != null;

    if (shouldListen && !_isListeningForReferences) {
      widget.formulaReferenceToInsert!.addListener(_handleReferenceToInsert);
      _isListeningForReferences = true;
    } else if (!shouldListen && _isListeningForReferences) {
      widget.formulaReferenceToInsert!.removeListener(_handleReferenceToInsert);
      _isListeningForReferences = false;
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_handleFocusChange);
    _textController.removeListener(_handleTextChanged);
    if (_isListeningForReferences) {
      widget.formulaReferenceToInsert?.removeListener(_handleReferenceToInsert);
    }
    _textController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  bool get _isThisCellActive =>
      widget.viewportController.selection.startRow == widget.row &&
      widget.viewportController.selection.startColumn == widget.column;

  /// Builds the cell's border. A plain unselected cell gets a uniform
  /// light gridline. Any cell within a range - the normal selection
  /// (blue) or an in-progress reference-range drag (orange) - only draws
  /// a colored line on the sides given by [edges] that sit on the outer
  /// boundary of that range; interior sides between two cells in the same
  /// range get the plain gridline instead, so the whole range reads as
  /// one unified outline rather than a grid of separate boxes. This
  /// applies equally to a range's anchor cell: being the drag/selection
  /// anchor does not mean it sits on the range's boundary (e.g. it can be
  /// the top-left corner of a range dragged down-and-right, in which case
  /// only its top and left sides are actually on the boundary).
  BoxBorder _cellBorder({
    required _SelectionEdges? edges,
    required Color gridColor,
    required TextStyleSpec style,
    required bool isRtl,
    Color rangeColor = Colors.blue,
    double rangeWidth = 2,
  }) {
    final gridline = BorderSide(color: gridColor, width: 0.5);
    final rangeLine = BorderSide(color: rangeColor, width: rangeWidth);

    BorderSide styledSide(String name) {
      final borderStyle = switch (name) {
        'top' => style.borderTopStyle,
        'right' => style.borderRightStyle,
        'bottom' => style.borderBottomStyle,
        _ => style.borderLeftStyle,
      };
      final borderColor = switch (name) {
        'top' => style.borderTopColor,
        'right' => style.borderRightColor,
        'bottom' => style.borderBottomColor,
        _ => style.borderLeftColor,
      };

      if (borderStyle != 'thin' && borderStyle != 'medium') {
        return gridline;
      }

      return BorderSide(
        color: parseHexColor(borderColor) ?? Colors.black,
        width: borderStyle == 'medium' ? 2 : 1,
      );
    }

    final selectedLeft = edges == null
        ? false
        : isRtl
        ? edges.right
        : edges.left;
    final selectedRight = edges == null
        ? false
        : isRtl
        ? edges.left
        : edges.right;

    return Border(
      top: edges?.top == true ? rangeLine : styledSide('top'),
      right: selectedRight ? rangeLine : styledSide('right'),
      bottom: edges?.bottom == true ? rangeLine : styledSide('bottom'),
      left: selectedLeft ? rangeLine : styledSide('left'),
    );
  }

  void _commit() {
    widget.spreadsheetController.editCell(
      row: widget.row,
      column: widget.column,
      value: _textController.text,
    );
    widget.viewportController.stopEditing();
    _resetFormulaEditingState();

    // Return keyboard focus to the grid so arrow-key navigation works
    // immediately after committing, without requiring an extra click or
    // Tab press. Deferred to the next frame since this cell is mid-swap
    // from its editing (TextField) form back to its plain form.
    //
    // Guarded against widget.viewportController.isEditing: if committing
    // this cell was triggered by a double-click landing on a DIFFERENT
    // cell (which starts editing that cell in the same gesture), we must
    // not steal focus back from that new cell's TextField.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!widget.viewportController.isEditing) {
        widget.gridFocusNode.requestFocus();
      }
    });
  }

  void _commitAndMoveDown() {
    _commit();
    widget.viewportController.moveDown();
  }

  /// Tab / Shift+Tab while editing: commit, then move to the next /
  /// previous cell in LOGICAL order (wrapping to the next / previous row).
  /// Same rule as Tab outside edit mode, and direction-independent - in
  /// RTL logical "next" is already the cell to the left.
  void _commitAndMoveByTab() {
    _commit();

    if (HardwareKeyboard.instance.isShiftPressed) {
      widget.viewportController.movePrevious();
    } else {
      widget.viewportController.moveNext();
    }
  }

  void _cancel() {
    widget.viewportController.stopEditing();
    _resetFormulaEditingState();
  }

  void _resetFormulaEditingState() {
    if (_isFormula) {
      _isFormula = false;
      widget.onFormulaEditingChanged?.call(false);
    }
    _syncReferenceListener();
  }

  @override
  Widget build(BuildContext context) {
    // Listen to both controllers. Content can change from an edit
    // (spreadsheetController) and selection/editing-mode can change
    // independently (viewportController) - a cell needs to redraw for
    // either.
    return AnimatedBuilder(
      animation: Listenable.merge([
        widget.spreadsheetController,
        widget.viewportController,
      ]),
      builder: (context, _) {
        final sheet = widget.spreadsheetController.spreadsheet?.activeSheet;
        if (sheet == null ||
            widget.row < 0 ||
            widget.row >= sheet.rows.length) {
          return const SizedBox.shrink();
        }

        final cells = sheet.rows[widget.row].cells;
        if (widget.column < 0 || widget.column >= cells.length) {
          return const SizedBox.shrink();
        }

        final cell = cells[widget.column];

        // The cell's own style merged over the sheet default, resolved to
        // a Flutter TextStyle (cached). Used for both the display Text
        // and the edit TextField so entering edit mode doesn't change
        // how the text looks.
        final fill = resolveCellFill(
          own: cell.style,
          defaults: sheet.textDefaults,
          appearance: sheet.appearance,
          row: widget.row,
        );
        final effectiveTextStyle = cell.style.mergedOver(sheet.textDefaults);
        final displayValue = formatCellValue(
          cell.value,
          effectiveTextStyle.numberFormat,
        );
        final cellTextStyle = readableOnFill(
          resolveCellTextStyle(effectiveTextStyle),
          fill,
        );
        final textAlignment = _textAlignment(
          effectiveTextStyle.horizontalAlignment,
        );
        final verticalAlignment = _verticalTextAlignment(
          effectiveTextStyle.verticalAlignment,
        );
        final cellAlignment = _cellAlignment(
          effectiveTextStyle.horizontalAlignment,
          effectiveTextStyle.verticalAlignment,
        );

        // What the cell looks like with no selection on it. The selection
        // tint is blended OVER this so a filled cell stays visibly filled
        // when selected, instead of the tint replacing the fill.
        final baseColor = fill ?? Colors.white;
        final gridColor =
            parseHexColor(sheet.appearance.gridColor) ?? Colors.grey.shade300;

        final selection = widget.viewportController.selection;
        final isSelected = _isWithinSelection(
          selection,
          widget.row,
          widget.column,
        );
        final isActiveCell = _isThisCellActive;
        final isEditingThisCell =
            isActiveCell && widget.viewportController.isEditing;

        // Which edges of THIS cell sit on the outer boundary of the
        // current selection range, so only those edges get a "range
        // border" drawn - giving one unified outline around the whole
        // selection instead of every selected cell drawing its own full
        // border.
        final selectionEdges = isSelected
            ? _selectionEdges(selection, widget.row, widget.column)
            : null;

        // Detect the transition into edit mode for THIS cell and seed the
        // local text buffer accordingly. This only runs once per edit
        // session (guarded by _wasEditing), not on every rebuild, so we
        // never stomp on what the user is actively typing.
        if (isEditingThisCell && !_wasEditing) {
          final replaceValue = widget.viewportController.replaceInitialValue;
          final initialValue = widget.viewportController.initialEditValue;

          // Seeding _textController.text below fires our OWN listener
          // (_handleTextChanged, attached in initState) synchronously,
          // as part of this same build - and if the seeded text is a
          // formula, that listener calls
          // widget.onFormulaEditingChanged -> SpreadsheetGrid.setState()
          // while SpreadsheetGrid (our ancestor) is still mid-build,
          // which Flutter forbids and throws for. Removing the listener
          // for just this programmatic assignment avoids that; we run
          // the equivalent check manually afterward, deferred to after
          // this frame completes.
          _textController.removeListener(_handleTextChanged);
          _textController.text = replaceValue
              ? (initialValue ?? '')
              : (cell.formula ?? cell.value);
          _textController.selection = TextSelection.collapsed(
            offset: _textController.text.length,
          );
          _textController.addListener(_handleTextChanged);

          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              _handleTextChanged();
              _focusNode.requestFocus();
            }
          });
        }
        _wasEditing = isEditingThisCell;
        _syncReferenceListener();

        if (isEditingThisCell) {
          return Container(
            decoration: BoxDecoration(
              color: baseColor,
              border: Border.all(color: Colors.blue, width: 2),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: TextField(
              controller: _textController,
              focusNode: _focusNode,
              autofocus: true,
              // Flutter web (and desktop) defaults to selecting ALL text
              // whenever a TextField (re)gains focus. That's fine for a
              // normal text field, but is actively harmful here: every
              // time focus is reclaimed after inserting a formula
              // reference (see _handleReferenceToInsert), the platform
              // default was selecting the entire formula text - so the
              // NEXT reference click would replace everything typed so
              // far instead of inserting at the cursor. Disabling it
              // makes focus changes preserve whatever selection/cursor
              // position we've explicitly set.
              selectAllOnFocus: false,
              style: cellTextStyle,
              textAlign: textAlignment,
              textAlignVertical: verticalAlignment,
              decoration: const InputDecoration(
                border: InputBorder.none,
                isDense: true,
                contentPadding: EdgeInsets.symmetric(vertical: 4),
              ),
              onSubmitted: (_) => _commitAndMoveDown(),
            ),
          );
        }

        return MouseRegion(
          onEnter: (event) {
            if (widget.isFormulaReferencePickingActive) {
              widget.onReferenceRangeDragEnter?.call(widget.row, widget.column);
            } else {
              widget.onDragEnter?.call(widget.row, widget.column);
            }
            widget.onDragUpdate?.call(event.position);
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (widget.isFormulaReferencePickingActive) {
                widget.onCellTapDuringFormulaEdit?.call(
                  widget.row,
                  widget.column,
                );
                return;
              }

              // Single-click-to-select, click-again-on-already-selected
              // to edit. This intentionally avoids onDoubleTap: Flutter's
              // tap/double-tap disambiguation fires onTap for the FIRST
              // click before it knows whether a second one is coming,
              // which raced against this cell's own edit-mode focus
              // request when double-click was used to enter editing -
              // sometimes leaving focus stuck on the grid instead of the
              // TextField. A single onTap that checks "am I already the
              // selected cell" has no such timing window.
              if (isActiveCell) {
                widget.viewportController.startEditing();
              } else {
                widget.viewportController.selectCell(widget.row, widget.column);
                // Explicitly reclaim grid focus here rather than relying
                // on this tap bubbling up to SpreadsheetGrid's outer
                // GestureDetector - a GestureDetector wrapping a
                // scrollable (as the grid now is, via TableView) isn't
                // guaranteed to receive taps that a child's own
                // GestureDetector already claimed, so a plain
                // select-a-different-cell click could otherwise leave
                // focus stranded on whatever had it before.
                widget.gridFocusNode.requestFocus();
              }
            },
            onLongPressStart: widget.enableTouchRangeSelection
                ? (details) => widget.onTouchRangeDragStart?.call(
                    widget.row,
                    widget.column,
                    details.localPosition,
                    details.globalPosition,
                  )
                : null,
            onLongPressMoveUpdate: widget.enableTouchRangeSelection
                ? (details) => widget.onTouchRangeDragUpdate?.call(
                    details.globalPosition,
                  )
                : null,
            onLongPressEnd: widget.enableTouchRangeSelection
                ? (_) => widget.onTouchRangeDragEnd?.call()
                : null,
            onPanStart: widget.enableTouchRangeSelection
                ? null
                : (details) {
                    if (widget.isFormulaReferencePickingActive) {
                      widget.onReferenceRangeDragStart?.call(
                        widget.row,
                        widget.column,
                        details.localPosition,
                        details.globalPosition,
                      );
                    } else {
                      widget.onDragStart?.call(
                        widget.row,
                        widget.column,
                        details.localPosition,
                        details.globalPosition,
                      );
                    }
                  },
            onPanUpdate: widget.enableTouchRangeSelection
                ? null
                : (details) => widget.onDragUpdate?.call(
                    details.globalPosition,
                  ),
            onPanEnd: widget.enableTouchRangeSelection
                ? null
                : (_) {
                    if (widget.isFormulaReferencePickingActive) {
                      widget.onReferenceRangeDragEnd?.call();
                    } else {
                      widget.onDragEnd?.call();
                    }
                  },
            onPanCancel: widget.enableTouchRangeSelection
                ? null
                : () {
                    if (widget.isFormulaReferencePickingActive) {
                      widget.onReferenceRangeDragEnd?.call();
                    } else {
                      widget.onDragEnd?.call();
                    }
                  },
            onLongPressCancel: widget.enableTouchRangeSelection
                ? () => widget.onTouchRangeDragEnd?.call()
                : null,
            child:
                ValueListenableBuilder<
                  ({CellPosition? start, CellPosition? end})
                >(
                  valueListenable: widget.referenceRangeDrag,
                  builder: (context, dragRange, _) {
                    final isInReferenceRangeDrag = _isWithinCellRange(
                      dragRange.start,
                      dragRange.end,
                      widget.row,
                      widget.column,
                    );

                    final referenceRangeEdges = isInReferenceRangeDrag
                        ? _rangeEdges(
                            startRow: dragRange.start!.row,
                            endRow: dragRange.end!.row,
                            startColumn: dragRange.start!.column,
                            endColumn: dragRange.end!.column,
                            row: widget.row,
                            column: widget.column,
                          )
                        : null;

                    return Container(
                      decoration: BoxDecoration(
                        color: isInReferenceRangeDrag
                            ? Color.alphaBlend(
                                Colors.orange.withValues(alpha: 0.15),
                                baseColor,
                              )
                            : isSelected
                            ? Color.alphaBlend(
                                Colors.blue.withValues(alpha: 0.08),
                                baseColor,
                              )
                            : baseColor,
                        border: isInReferenceRangeDrag
                            ? _cellBorder(
                                edges: referenceRangeEdges,
                                gridColor: gridColor,
                                style: effectiveTextStyle,
                                isRtl: sheet.isRtl,
                                rangeColor: Colors.orange,
                                rangeWidth: 1,
                              )
                            : _cellBorder(
                                edges: selectionEdges,
                                gridColor: gridColor,
                                style: effectiveTextStyle,
                                isRtl: sheet.isRtl,
                              ),
                      ),
                      alignment: cellAlignment,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        displayValue,
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                        textAlign: textAlignment,
                        style: cellTextStyle,
                      ),
                    );
                  },
                ),
          ),
        );
      },
    );
  }

  TextAlign _textAlignment(String? alignment) {
    switch (alignment) {
      case 'left':
        return TextAlign.left;
      case 'center':
        return TextAlign.center;
      case 'right':
        return TextAlign.right;
      default:
        return TextAlign.start;
    }
  }

  TextAlignVertical _verticalTextAlignment(String? alignment) {
    switch (alignment) {
      case 'top':
        return TextAlignVertical.top;
      case 'bottom':
        return TextAlignVertical.bottom;
      default:
        return TextAlignVertical.center;
    }
  }

  AlignmentGeometry _cellAlignment(String? horizontal, String? vertical) {
    final y = switch (vertical) {
      'top' => -1.0,
      'bottom' => 1.0,
      _ => 0.0,
    };

    switch (horizontal) {
      case 'left':
        return Alignment(-1, y);
      case 'center':
        return Alignment(0, y);
      case 'right':
        return Alignment(1, y);
      default:
        return AlignmentDirectional(-1, y);
    }
  }

  bool _isWithinCellRange(
    CellPosition? start,
    CellPosition? end,
    int row,
    int column,
  ) {
    if (start == null || end == null) {
      return false;
    }
    final firstRow = start.row <= end.row ? start.row : end.row;
    final lastRow = start.row >= end.row ? start.row : end.row;
    final firstColumn = start.column <= end.column ? start.column : end.column;
    final lastColumn = start.column >= end.column ? start.column : end.column;

    return row >= firstRow &&
        row <= lastRow &&
        column >= firstColumn &&
        column <= lastColumn;
  }

  bool _isWithinSelection(SelectionModel selection, int row, int column) {
    final firstRow = selection.startRow <= selection.endRow
        ? selection.startRow
        : selection.endRow;
    final lastRow = selection.startRow >= selection.endRow
        ? selection.startRow
        : selection.endRow;
    final firstColumn = selection.startColumn <= selection.endColumn
        ? selection.startColumn
        : selection.endColumn;
    final lastColumn = selection.startColumn >= selection.endColumn
        ? selection.startColumn
        : selection.endColumn;

    return row >= firstRow &&
        row <= lastRow &&
        column >= firstColumn &&
        column <= lastColumn;
  }

  /// Returns which sides of the cell at (row, column) sit on the outer
  /// boundary of the current selection range - e.g. the top-left cell of
  /// a multi-cell range has its top and left edges on the boundary, but
  /// not its bottom/right (since a selected neighbor continues there).
  /// Only called when the cell is already known to be within the
  /// selection.
  _SelectionEdges _selectionEdges(
    SelectionModel selection,
    int row,
    int column,
  ) {
    return _rangeEdges(
      startRow: selection.startRow,
      endRow: selection.endRow,
      startColumn: selection.startColumn,
      endColumn: selection.endColumn,
      row: row,
      column: column,
    );
  }

  /// Which sides of the cell at (row, column) sit on the outer boundary
  /// of the range spanning (startRow, startColumn) to (endRow, endColumn)
  /// - the shared min/max math behind both [_selectionEdges] (for the
  /// normal cell selection) and the reference-range-drag highlight (for
  /// a formula range like "B1:B3" being dragged out).
  _SelectionEdges _rangeEdges({
    required int startRow,
    required int endRow,
    required int startColumn,
    required int endColumn,
    required int row,
    required int column,
  }) {
    final firstRow = startRow <= endRow ? startRow : endRow;
    final lastRow = startRow >= endRow ? startRow : endRow;
    final firstColumn = startColumn <= endColumn ? startColumn : endColumn;
    final lastColumn = startColumn >= endColumn ? startColumn : endColumn;

    return _SelectionEdges(
      top: row == firstRow,
      bottom: row == lastRow,
      left: column == firstColumn,
      right: column == lastColumn,
    );
  }
}

/// Which sides of a single cell sit on the outer boundary of the current
/// selection range.
class _SelectionEdges {
  const _SelectionEdges({
    required this.top,
    required this.bottom,
    required this.left,
    required this.right,
  });

  final bool top;
  final bool bottom;
  final bool left;
  final bool right;
}

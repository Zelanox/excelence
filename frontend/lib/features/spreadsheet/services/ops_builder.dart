import 'dart:math';

import '../models/sheet_model.dart';

/// The most changes the server accepts in one batch.
const int maxOpsBatchSize = 500;

/// Builds the shared envelope for an operation batch. Sheet-management
/// operations do not target one sheet and therefore omit [sheetId].
Map<String, dynamic>? buildOpsBatch({
  required List<Map<String, dynamic>> ops,
  required String clientBatchId,
  int baseRevision = 0,
  String? sheetId,
}) {
  if (ops.isEmpty || ops.length > maxOpsBatchSize) {
    return null;
  }

  final batch = <String, dynamic>{
    'client_batch_id': clientBatchId,
    'base_revision': baseRevision,
    'ops': ops,
  };
  if (sheetId != null) {
    batch['sheet_id'] = sheetId;
  }

  return batch;
}

/// Makes the `client_batch_id` of each batch. The server remembers them, so
/// that a batch sent twice (the answer got lost and the client tried again)
/// is applied only once.
class BatchIdGenerator {
  final String _salt = Random().nextInt(1 << 30).toRadixString(36);
  int _count = 0;

  String next() {
    _count++;
    return 'b$_salt-${_count.toRadixString(36)}';
  }
}

/// A batch that sets [edits] (rows and columns as positions in [sheet]'s
/// canonical data, like everything the controller sends), addressed by the
/// stable row, column and sheet IDs instead of positions.
///
/// Returns null when the batch can't be made safely, and the caller should
/// use the older position-based request instead: the sheet's IDs are
/// missing or out of step with its shape, an edit lies outside the sheet,
/// or there are more changes than one batch may hold (the old request sends
/// them all as one undoable step).
Map<String, dynamic>? buildSetCellsBatch({
  required SheetModel sheet,
  required List<({int row, int column, String value})> edits,
  required String clientBatchId,
  int baseRevision = 0,
}) {
  if (!sheet.hasIds || edits.isEmpty || edits.length > maxOpsBatchSize) {
    return null;
  }

  final cells = <Map<String, dynamic>>[];

  for (final edit in edits) {
    final validRow = edit.row >= 0 && edit.row < sheet.rowIds.length;
    final validColumn =
        edit.column >= 0 && edit.column < sheet.columnIds.length;

    if (!validRow || !validColumn) {
      return null;
    }

    cells.add({
      'row': sheet.rowIds[edit.row],
      'column': sheet.columnIds[edit.column],
      'value': edit.value,
    });
  }

  return buildOpsBatch(
    clientBatchId: clientBatchId,
    baseRevision: baseRevision,
    sheetId: sheet.sheetId,
    ops: [
      {'op': 'set_cells', 'cells': cells},
    ],
  );
}

/// Builds one or more `set_cell_style` operations from canonical row and
/// column ranges in [sheet]. The live protocol uses stable IDs, never grid
/// positions.
List<Map<String, dynamic>>? buildSetCellStyleOps({
  required SheetModel sheet,
  required List<
    ({
      int startRow,
      int startColumn,
      int endRow,
      int endColumn,
      Map<String, dynamic> style,
      List<String> reset,
    })
  >
  patches,
}) {
  if (!sheet.hasIds || patches.isEmpty) {
    return null;
  }

  final ops = <Map<String, dynamic>>[];

  for (final patch in patches) {
    final startRow = patch.startRow;
    final endRow = patch.endRow;
    final startColumn = patch.startColumn;
    final endColumn = patch.endColumn;

    if (startRow < 0 ||
        endRow < 0 ||
        startRow >= sheet.rowIds.length ||
        endRow >= sheet.rowIds.length ||
        startColumn < 0 ||
        endColumn < 0 ||
        startColumn >= sheet.columnIds.length ||
        endColumn >= sheet.columnIds.length) {
      return null;
    }

    final firstRow = startRow < endRow ? startRow : endRow;
    final lastRow = startRow > endRow ? startRow : endRow;
    final firstColumn = startColumn < endColumn ? startColumn : endColumn;
    final lastColumn = startColumn > endColumn ? startColumn : endColumn;

    ops.add({
      'op': 'set_cell_style',
      'ranges': [
        {
          'start_row': sheet.rowIds[firstRow],
          'end_row': sheet.rowIds[lastRow],
          'start_column': sheet.columnIds[firstColumn],
          'end_column': sheet.columnIds[lastColumn],
        },
      ],
      'style': patch.style,
      'reset': patch.reset,
    });
  }

  return ops;
}

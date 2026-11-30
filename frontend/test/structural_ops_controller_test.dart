import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/features/spreadsheet/controllers/spreadsheet_controller.dart';
import 'package:frontend/features/spreadsheet/models/cell_model.dart';
import 'package:frontend/features/spreadsheet/models/row_model.dart';
import 'package:frontend/features/spreadsheet/models/sheet_model.dart';
import 'package:frontend/features/spreadsheet/services/spreadsheet_service.dart';
import 'support/fake_spreadsheet_service.dart';

class _StructuralOpsService extends FakeService {
  final List<Map<String, dynamic>> batches = [];

  @override
  Future<OpsResult> submitOps(Map<String, dynamic> batch) async {
    batches.add(batch);
    return OpsResult(accepted: true, revision: batches.length);
  }

  @override
  Future<SpreadsheetData> loadData() async => SpreadsheetData(
    headers: const ['A', 'B'],
    rows: const [
      {'A': 'one', 'B': 'two'},
      {'A': 'three', 'B': 'four'},
    ],
    rowCount: 2,
    columnCount: 2,
    sheetId: 's1',
    rowIds: const ['r1', 'r2'],
    columnIds: const ['c1', 'c2'],
  );
}

class _SheetOpsService extends _StructuralOpsService {
  final Map<String, String> sheetIds = {'Sheet1': 's1', 'Archive': 's2'};
  String currentSheet = 'Sheet1';

  @override
  Future<SheetsData> sheets() async => SheetsData(
    sheetNames: sheetIds.keys.toList(),
    sheetIds: sheetIds.values.toList(),
    currentSheet: currentSheet,
  );

  @override
  Future<OpsResult> submitOps(Map<String, dynamic> batch) async {
    batches.add(batch);
    final op = (batch['ops'] as List).single as Map<String, dynamic>;
    switch (op['op']) {
      case 'add_sheet':
        final id = 's${sheetIds.length + 1}';
        sheetIds[op['name'] as String] = id;
        currentSheet = op['name'] as String;
        break;
      case 'rename_sheet':
        final oldName = sheetIds.entries
            .singleWhere((entry) => entry.value == op['sheet'])
            .key;
        final id = sheetIds.remove(oldName)!;
        sheetIds[op['name'] as String] = id;
        break;
      case 'delete_sheet':
        final name = sheetIds.entries
            .singleWhere((entry) => entry.value == op['sheet'])
            .key;
        sheetIds.remove(name);
        if (currentSheet == name) currentSheet = sheetIds.keys.first;
        break;
    }

    return OpsResult(accepted: true, revision: batches.length);
  }
}

SheetModel _sheet() => SheetModel(
  name: 'Sheet1',
  headers: const ['A', 'B'],
  allRows: [
    for (var row = 0; row < 2; row++)
      RowModel(
        index: row,
        cells: [
          for (var column = 0; column < 2; column++)
            CellModel(row: row, column: column),
        ],
      ),
  ],
  sheetId: 's1',
  rowIds: const ['r1', 'r2'],
  columnIds: const ['c1', 'c2'],
);

void main() {
  test(
    'sheet operations use stable sheet IDs and broadcast new sheets',
    () async {
      final service = _SheetOpsService();
      final controller = SpreadsheetController(service);
      addTearDown(controller.dispose);
      controller.showSheetForTesting(_sheet());

      await controller.addSheet('New');
      await controller.renameSheet(oldName: 'Archive', newName: 'Backups');
      await controller.deleteSheet('Backups');

      expect(service.batches.map((batch) => batch['ops']), [
        [
          {'op': 'add_sheet', 'name': 'New'},
        ],
        [
          {'op': 'rename_sheet', 'sheet': 's2', 'name': 'Backups'},
        ],
        [
          {'op': 'delete_sheet', 'sheet': 's2'},
        ],
      ]);
      expect(
        service.batches.every((batch) => !batch.containsKey('sheet_id')),
        isTrue,
      );
      expect(controller.spreadsheet!.availableSheetNames, ['Sheet1', 'New']);
      expect(controller.spreadsheet!.activeSheet.name, 'New');
    },
  );

  test('row, column and width changes submit stable-ID operations', () async {
    final service = _StructuralOpsService();
    final controller = SpreadsheetController(service);
    addTearDown(controller.dispose);
    controller.showSheetForTesting(_sheet());

    await controller.insertRow(index: 1);
    await controller.deleteRow(index: 0);
    await controller.insertColumn(name: 'C', index: 1);
    await controller.deleteColumn(name: 'B');
    await controller.renameColumn(oldName: 'A', newName: 'Name');
    controller.setColumnWidth(name: 'B', width: 140);
    await controller.flushPendingChanges();

    expect(service.batches.map((batch) => (batch['ops'] as List).single), [
      {'op': 'insert_row', 'before': 'r2'},
      {'op': 'delete_row', 'row': 'r1'},
      {'op': 'insert_column', 'name': 'C', 'before': 'c2'},
      {'op': 'delete_column', 'column': 'c2'},
      {'op': 'rename_column', 'column': 'c1', 'name': 'Name'},
      {'op': 'set_column_width', 'column': 'c2', 'width': 140.0},
    ]);
    expect(service.batches.every((batch) => batch['sheet_id'] == 's1'), isTrue);
  });
}

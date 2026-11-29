import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/api/api_client.dart';
import 'package:frontend/features/spreadsheet/controllers/spreadsheet_controller.dart';
import 'package:frontend/features/spreadsheet/controllers/viewport_controller.dart';
import 'package:frontend/features/spreadsheet/models/cell_model.dart';
import 'package:frontend/features/spreadsheet/models/cell_number_formatter.dart';
import 'package:frontend/features/spreadsheet/models/row_model.dart';
import 'package:frontend/features/spreadsheet/models/sheet_model.dart';
import 'package:frontend/features/spreadsheet/models/text_style_spec.dart';
import 'package:frontend/features/spreadsheet/presentation_v2/widgets/spreadsheet_grid.dart';
import 'package:frontend/features/shell/widgets/toolbar.dart';
import 'package:frontend/features/spreadsheet/services/spreadsheet_service.dart';

class _NumberFormatService extends SpreadsheetService {
  _NumberFormatService() : super(ApiClient(baseUrl: 'http://localhost'));

  Map<String, dynamic>? savedStyle;

  @override
  Future<SpreadsheetData> setCellStyles({
    required List<({int startRow, int startColumn, int endRow, int endColumn})>
    ranges,
    required Map<String, dynamic> style,
    required List<String> reset,
  }) async {
    savedStyle = style;
    return SpreadsheetData(
      headers: const ['Rate'],
      rows: const [
        {'Rate': '0.125'},
      ],
      rowCount: 1,
      columnCount: 1,
    );
  }

  @override
  Future<void> saveDocument({bool auto = false}) async {}
}

void main() {
  test('number-format styles serialize and reset independently', () {
    const style = TextStyleSpec(numberFormat: 'percent');

    expect(TextStyleSpec.fromJson(style.toJson()), style);
    expect(style.toJson(), {'number_format': 'percent'});
    expect(
      style.applied(
        TextStyleSpec.empty,
        reset: {TextStyleSpec.fieldNumberFormat},
      ),
      TextStyleSpec.empty,
    );
    expect(
      TextStyleSpec.fromJson({'number_format': 'custom'}),
      TextStyleSpec.empty,
    );
  });

  test(
    'number and currency formats preserve values and use Western digits',
    () {
      const cases = {
        '0': '0.00',
        '-1234.5': '-1,234.50',
        '1e15': '1,000,000,000,000,000.00',
        '0.000001': '0.00',
        'words': 'words',
        '#ERROR!': '#ERROR!',
        '': '',
      };

      for (final entry in cases.entries) {
        expect(formatCellValue(entry.key, 'number'), entry.value);
        expect(formatCellValue(entry.key, 'currency'), entry.value);
      }

      expect(formatCellValue('1e15', 'general'), '1e15');
      expect(formatCellValue('12.5', 'text'), '12.5');
    },
  );

  test('percent format scales numeric values but passes text through', () {
    expect(formatCellValue('0', 'percent'), '0.00%');
    expect(formatCellValue('-0.125', 'percent'), '-12.50%');
    expect(formatCellValue('1e15', 'percent'), '100,000,000,000,000,000.00%');
    expect(formatCellValue('0.000001', 'percent'), '0.00%');
    expect(formatCellValue('words', 'percent'), 'words');
    expect(formatCellValue('#ERROR!', 'percent'), '#ERROR!');
    expect(formatCellValue('', 'percent'), '');
  });

  test('date format converts valid Excel serials and preserves non-dates', () {
    expect(formatCellValue('0', 'date'), '1899-12-30');
    expect(formatCellValue('1', 'date'), '1900-01-01');
    expect(formatCellValue('59', 'date'), '1900-02-28');
    expect(formatCellValue('60', 'date'), '1900-02-28');
    expect(formatCellValue('61', 'date'), '1900-03-01');
    expect(formatCellValue('45292', 'date'), '2024-01-01');
    expect(formatCellValue('-1', 'date'), '-1');
    expect(formatCellValue('1e15', 'date'), '1e15');
    expect(formatCellValue('words', 'date'), 'words');
    expect(formatCellValue('#ERROR!', 'date'), '#ERROR!');
    expect(formatCellValue('', 'date'), '');
  });

  testWidgets('the grid formats display text without changing cell values', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final controller = SpreadsheetController(
      SpreadsheetService(ApiClient(baseUrl: 'http://localhost')),
    );
    final viewport = ViewportController();
    controller.showSheetForTesting(
      SheetModel(
        name: 'Sheet1',
        headers: const ['Rate'],
        allRows: const [
          RowModel(
            index: 0,
            cells: [
              CellModel(
                row: 0,
                column: 0,
                value: '0.125',
                style: TextStyleSpec(numberFormat: 'percent'),
              ),
            ],
          ),
        ],
        sheetId: 's1',
        rowIds: const ['r1'],
        columnIds: const ['c1'],
      ),
    );
    addTearDown(controller.dispose);
    addTearDown(viewport.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SpreadsheetGrid(
            spreadsheetController: controller,
            viewportController: viewport,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('12.50%'), findsOneWidget);
    expect(
      controller.spreadsheet!.activeSheet.allRows.first.cells.first.value,
      '0.125',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('the toolbar applies the selected number format', (tester) async {
    final service = _NumberFormatService();
    final controller = SpreadsheetController(service);
    final viewport = ViewportController();
    controller.showSheetForTesting(
      SheetModel(
        name: 'Sheet1',
        headers: const ['Rate'],
        allRows: const [
          RowModel(
            index: 0,
            cells: [CellModel(row: 0, column: 0, value: '0.125')],
          ),
        ],
        sheetId: 's1',
        rowIds: const ['r1'],
        columnIds: const ['c1'],
      ),
    );
    addTearDown(controller.dispose);
    addTearDown(viewport.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Toolbar(
            spreadsheetController: controller,
            viewportController: viewport,
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('Number format'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.ancestor(
        of: find.text('Percent'),
        matching: find.byType(CheckedPopupMenuItem<String>),
      ),
    );
    await tester.pumpAndSettle();

    expect(controller.effectiveTextStyleAt(0, 0).numberFormat, 'percent');
    expect(service.savedStyle, {'number_format': 'percent'});
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}

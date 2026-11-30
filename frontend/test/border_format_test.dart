import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/api/api_client.dart';
import 'package:frontend/features/shell/widgets/toolbar.dart';
import 'package:frontend/features/spreadsheet/controllers/spreadsheet_controller.dart';
import 'package:frontend/features/spreadsheet/controllers/viewport_controller.dart';
import 'package:frontend/features/spreadsheet/models/cell_model.dart';
import 'package:frontend/features/spreadsheet/models/row_model.dart';
import 'package:frontend/features/spreadsheet/models/sheet_model.dart';
import 'package:frontend/features/spreadsheet/models/text_style_spec.dart';
import 'package:frontend/features/spreadsheet/presentation_v2/widgets/spreadsheet_grid.dart';
import 'package:frontend/features/spreadsheet/services/spreadsheet_service.dart';

class _BorderService extends SpreadsheetService {
  _BorderService() : super(ApiClient(baseUrl: 'http://localhost'));

  List<
    ({
      int startRow,
      int startColumn,
      int endRow,
      int endColumn,
      Map<String, dynamic> style,
      List<String> reset,
    })
  >?
  savedPatches;
  int patchCalls = 0;

  @override
  Future<SpreadsheetData> setCellStylePatches({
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
  }) async {
    patchCalls++;
    savedPatches = patches;
    return SpreadsheetData(
      headers: const ['A', 'B'],
      rows: const [
        {'A': 'one', 'B': 'two'},
        {'A': 'three', 'B': 'four'},
      ],
      rowCount: 2,
      columnCount: 2,
    );
  }

  @override
  Future<void> saveDocument({bool auto = false}) async {}
}

SheetModel _sheet({TextStyleSpec cellStyle = TextStyleSpec.empty}) {
  return SheetModel(
    name: 'Sheet1',
    headers: const ['A', 'B'],
    allRows: [
      RowModel(
        index: 0,
        cells: [
          CellModel(row: 0, column: 0, value: 'one', style: cellStyle),
          const CellModel(row: 0, column: 1, value: 'two'),
        ],
      ),
      const RowModel(
        index: 1,
        cells: [
          CellModel(row: 1, column: 0, value: 'three'),
          CellModel(row: 1, column: 1, value: 'four'),
        ],
      ),
    ],
    sheetId: 's1',
    rowIds: const ['r1', 'r2'],
    columnIds: const ['c1', 'c2'],
  );
}

void main() {
  test('border style fields serialize, merge and reset independently', () {
    const style = TextStyleSpec(
      borderTopStyle: 'medium',
      borderTopColor: 'AABBCC',
      borderLeftStyle: 'thin',
    );

    expect(TextStyleSpec.fromJson(style.toJson()), style);
    expect(style.borderTopColor, 'AABBCC');
    expect(
      TextStyleSpec.fromJson({'border_top_color': '#aabbcc'}).borderTopColor,
      'AABBCC',
    );
    expect(
      style.applied(
        TextStyleSpec.empty,
        reset: {TextStyleSpec.fieldBorderTopStyle},
      ),
      const TextStyleSpec(borderTopColor: 'AABBCC', borderLeftStyle: 'thin'),
    );
    expect(
      TextStyleSpec.fromJson({'border_right_style': 'double'}),
      TextStyleSpec.empty,
    );
  });

  testWidgets(
    'the grid renders a cell border with its requested weight/color',
    (tester) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final controller = SpreadsheetController(_BorderService())
        ..showSheetForTesting(
          _sheet(
            cellStyle: const TextStyleSpec(
              borderTopStyle: 'medium',
              borderTopColor: 'FF0000',
            ),
          ),
        );
      final viewport = ViewportController();
      viewport.selectCell(1, 1);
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

      final borders = tester
          .widgetList<Container>(find.byType(Container))
          .map((container) => container.decoration)
          .whereType<BoxDecoration>()
          .map((decoration) => decoration.border)
          .whereType<Border>()
          .map((border) => (border.top.width, border.top.color.toARGB32()))
          .toList();
      expect(
        borders,
        contains((2.0, 0xFFFF0000)),
        reason: 'Rendered cell borders: $borders',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('outer-border preset applies paired edges in one save', (
    tester,
  ) async {
    final service = _BorderService();
    final controller = SpreadsheetController(service)
      ..showSheetForTesting(_sheet());
    final viewport = ViewportController();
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
    await tester.tap(find.byTooltip('Borders'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Outer borders'));
    await tester.pumpAndSettle();

    final sheet = controller.spreadsheet!.activeSheet;
    expect(sheet.allRows[0].cells[0].style.borderTopStyle, 'thin');
    expect(sheet.allRows[0].cells[0].style.borderLeftStyle, 'thin');
    expect(sheet.allRows[0].cells[0].style.borderBottomStyle, 'thin');
    expect(sheet.allRows[0].cells[0].style.borderRightStyle, 'thin');
    expect(sheet.allRows[1].cells[0].style.borderTopStyle, 'thin');
    expect(sheet.allRows[0].cells[1].style.borderLeftStyle, 'thin');
    expect(service.savedPatches, isNotEmpty);
    expect(service.patchCalls, 1);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
  });
}

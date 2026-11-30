import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/features/spreadsheet/controllers/spreadsheet_controller.dart';
import 'package:frontend/features/spreadsheet/controllers/viewport_controller.dart';
import 'package:frontend/features/spreadsheet/models/cell_model.dart';
import 'package:frontend/features/spreadsheet/models/row_model.dart';
import 'package:frontend/features/spreadsheet/models/sheet_model.dart';
import 'package:frontend/features/spreadsheet/presentation_v2/widgets/grid_cell.dart';
import 'package:frontend/features/spreadsheet/presentation_v2/widgets/grid_column_header.dart';
import 'package:frontend/features/spreadsheet/presentation_v2/widgets/grid_row_header.dart';
import 'package:frontend/features/spreadsheet/presentation_v2/widgets/spreadsheet_grid.dart';
import 'package:frontend/features/shell/widgets/sheet_tabs.dart';

import 'support/fake_spreadsheet_service.dart';

Future<(SpreadsheetController, ViewportController)> _mountGrid(
  WidgetTester tester, {
  int rowCount = 4,
  int columnCount = 3,
  bool isRtl = false,
  TargetPlatform platform = TargetPlatform.android,
}) async {
  tester.view.physicalSize = const Size(800, 600);
  tester.view.devicePixelRatio = 1;

  final spreadsheet = SpreadsheetController(FakeService());
  final viewport = ViewportController();
  spreadsheet.showSheetForTesting(
    SheetModel(
      name: 'Sheet1',
      headers: List.generate(columnCount, (column) => 'Column $column'),
      isRtl: isRtl,
      allRows: List.generate(
        rowCount,
        (row) => RowModel(
          index: row,
          cells: List.generate(
            columnCount,
            (column) =>
                CellModel(row: row, column: column, value: '$row:$column'),
          ),
        ),
      ),
      rowIds: List.generate(rowCount, (row) => 'row-$row'),
      columnIds: List.generate(columnCount, (column) => 'column-$column'),
    ),
  );
  addTearDown(spreadsheet.dispose);
  addTearDown(viewport.dispose);

  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: platform),
      home: Scaffold(
        body: SpreadsheetGrid(
          spreadsheetController: spreadsheet,
          viewportController: viewport,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (spreadsheet, viewport);
}

Finder _cell(int row, int column) => find.byWidgetPredicate(
  (widget) =>
      widget is GridCell && widget.row == row && widget.column == column,
);

void main() {
  testWidgets('mouse drag auto-scrolls the grid at its bottom-right edge', (
    tester,
  ) async {
    final (_, viewport) = await _mountGrid(
      tester,
      rowCount: 80,
      columnCount: 20,
      platform: TargetPlatform.windows,
    );
    final start = tester.getCenter(_cell(0, 0));
    final gesture = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(0, 30));
    await tester.pump();
    await gesture.moveTo(const Offset(784, 590));
    await tester.pump();

    final rowBeforeAutoScroll = viewport.selection.endRow;
    final columnBeforeAutoScroll = viewport.selection.endColumn;
    await tester.pump(const Duration(milliseconds: 400));

    expect(viewport.selection.endRow, greaterThan(rowBeforeAutoScroll));
    expect(viewport.selection.endColumn, greaterThan(columnBeforeAutoScroll));

    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('long-press drag auto-scrolls on touch at the lower edge', (
    tester,
  ) async {
    final (_, viewport) = await _mountGrid(tester, rowCount: 80);
    final start = tester.getCenter(_cell(0, 0));
    final gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.moveTo(Offset(start.dx, 590));
    await tester.pump();

    final rowBeforeAutoScroll = viewport.selection.endRow;
    await tester.pump(const Duration(milliseconds: 400));

    expect(viewport.selection.endRow, greaterThan(rowBeforeAutoScroll));

    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('long-press and drag selects a touch range', (tester) async {
    final (_, viewport) = await _mountGrid(tester);
    final start = tester.getCenter(_cell(0, 0));
    final end = tester.getCenter(_cell(2, 1));
    final gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.moveTo(end);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(viewport.selection.startRow, 0);
    expect(viewport.selection.startColumn, 0);
    expect(viewport.selection.endRow, 2);
    expect(viewport.selection.endColumn, 1);
  });

  testWidgets('long-press and drag selects correctly in an RTL sheet', (
    tester,
  ) async {
    final (_, viewport) = await _mountGrid(tester, isRtl: true);
    final start = tester.getCenter(_cell(0, 0));
    final end = tester.getCenter(_cell(2, 1));
    final gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.moveTo(end);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(viewport.selection.startRow, 0);
    expect(viewport.selection.startColumn, 0);
    expect(viewport.selection.endRow, 2);
    expect(viewport.selection.endColumn, 1);
  });

  testWidgets('touch range coordinates account for vertical scrolling', (
    tester,
  ) async {
    final (_, viewport) = await _mountGrid(tester, rowCount: 30);
    await tester.drag(_cell(0, 0), const Offset(0, -120));
    await tester.pumpAndSettle();

    final start = tester.getCenter(_cell(7, 0));
    final end = tester.getCenter(_cell(9, 1));
    final gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.moveTo(end);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(viewport.selection.startRow, 7);
    expect(viewport.selection.startColumn, 0);
    expect(viewport.selection.endRow, 9);
    expect(viewport.selection.endColumn, 1);
  });

  testWidgets('an ordinary touch swipe scrolls instead of selecting a range', (
    tester,
  ) async {
    final (_, viewport) = await _mountGrid(tester, rowCount: 30);
    final rowFiveTopBefore = tester.getTopLeft(_cell(5, 0)).dy;

    await tester.drag(_cell(0, 0), const Offset(0, -120));
    await tester.pumpAndSettle();

    expect(tester.getTopLeft(_cell(5, 0)).dy, lessThan(rowFiveTopBefore));
    expect(viewport.selection.startRow, 0);
    expect(viewport.selection.endRow, 0);
    expect(viewport.isEditing, isFalse);
  });

  testWidgets('tapping another cell selects it, then edits on the next tap', (
    tester,
  ) async {
    final (_, viewport) = await _mountGrid(tester);

    await tester.tap(_cell(0, 1));
    await tester.pumpAndSettle();
    expect(viewport.selection.startColumn, 1);
    expect(viewport.isEditing, isFalse);

    await tester.tap(_cell(0, 1));
    await tester.pumpAndSettle();
    expect(viewport.isEditing, isTrue);
  });

  testWidgets('long-pressing a row header opens row actions', (tester) async {
    await _mountGrid(tester);

    await tester.longPress(find.byType(GridRowHeader).first);
    await tester.pumpAndSettle();

    expect(find.text('Row height...'), findsOneWidget);
    expect(find.text('Delete row'), findsOneWidget);
  });

  testWidgets('long-pressing a column header opens column actions', (
    tester,
  ) async {
    await _mountGrid(tester);

    await tester.longPress(find.byType(GridColumnHeader).first);
    await tester.pumpAndSettle();

    expect(find.text('Sort ascending'), findsOneWidget);
    expect(find.text('Sort descending'), findsOneWidget);
    expect(find.text('Rename column'), findsOneWidget);
    expect(find.text('Delete column'), findsOneWidget);
  });

  testWidgets('sheet actions are available by long-press with touch targets', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final spreadsheet = SpreadsheetController(FakeService());
    spreadsheet.showSheetForTesting(
      SheetModel(
        name: 'Sheet1',
        headers: const ['A'],
        allRows: const [
          RowModel(
            index: 0,
            cells: [CellModel(row: 0, column: 0, value: 'value')],
          ),
        ],
      ),
    );
    addTearDown(spreadsheet.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.android),
        home: Scaffold(body: SheetTabs(spreadsheetController: spreadsheet)),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.getSize(find.byTooltip('Add sheet')).height,
      greaterThanOrEqualTo(48),
    );
    final tabDecoration = find
        .ancestor(of: find.text('Sheet1'), matching: find.byType(Container))
        .first;
    expect(tester.getSize(tabDecoration).height, greaterThanOrEqualTo(44));

    await tester.longPress(find.text('Sheet1'));
    await tester.pumpAndSettle();

    expect(find.text('Rename sheet'), findsOneWidget);
    expect(find.text('Delete sheet'), findsOneWidget);
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/features/shell/widgets/app_menu_bar.dart';
import 'package:frontend/features/spreadsheet/controllers/spreadsheet_controller.dart';
import 'package:frontend/features/spreadsheet/models/cell_model.dart';
import 'package:frontend/features/spreadsheet/models/row_model.dart';
import 'package:frontend/features/spreadsheet/models/sheet_model.dart';

import 'support/fake_spreadsheet_service.dart';

/// The top menus already have their final shape: items that are not built
/// yet are shown greyed out and do nothing.

Future<SpreadsheetController> pumpBar(
  WidgetTester tester, {
  double width = 800,
  bool mobile = false,
  bool withDocument = false,
}) async {
  tester.view.physicalSize = Size(width, 600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final controller = SpreadsheetController(FakeService());
  addTearDown(controller.dispose);
  if (withDocument) {
    controller.showSheetForTesting(
      SheetModel(
        name: 'Sheet1',
        headers: const ['A', 'B'],
        allRows: [
          RowModel(
            index: 0,
            cells: [CellModel(row: 0, column: 0), CellModel(row: 0, column: 1)],
          ),
        ],
        sheetId: 's1',
        rowIds: const ['r1'],
        columnIds: const ['c1', 'c2'],
      ),
    );
  }

  await tester.pumpWidget(
    MaterialApp(
      theme: mobile ? ThemeData(platform: TargetPlatform.android) : null,
      home: Scaffold(
        body: Column(children: [AppMenuBar(spreadsheetController: controller)]),
      ),
    ),
  );
  return controller;
}

bool isEnabled(WidgetTester tester, String label) {
  final item =
      tester.widget(
            find.ancestor(
              of: find.text(label),
              matching: find.byWidgetPredicate(
                (widget) => widget is PopupMenuItem,
              ),
            ),
          )
          as PopupMenuItem;

  return item.enabled;
}

void main() {
  test('every top menu has planned items', () {
    expect(
      plannedMenuItems.keys,
      containsAll(['File', 'Edit', 'View', 'Insert', 'Data', 'Tools', 'Help']),
    );

    for (final entry in plannedMenuItems.entries) {
      expect(entry.value, isNotEmpty, reason: entry.key);
    }
  });

  for (final menu in ['Edit', 'View', 'Insert', 'Data', 'Tools', 'Help']) {
    testWidgets('$menu opens and all its items are greyed out', (tester) async {
      await pumpBar(tester);

      await tester.tap(find.text(menu));
      await tester.pumpAndSettle();

      for (final item in plannedMenuItems[menu]!) {
        expect(find.text(item), findsOneWidget, reason: item);
        expect(isEnabled(tester, item), isFalse, reason: item);
      }
    });
  }

  testWidgets('the File menu lists its planned items greyed out too', (
    tester,
  ) async {
    await pumpBar(tester);

    await tester.tap(find.text('File'));
    await tester.pumpAndSettle();

    for (final item in plannedMenuItems['File']!) {
      expect(find.text(item), findsOneWidget, reason: item);
      expect(isEnabled(tester, item), isFalse, reason: item);
    }

    // The working items are still enabled.
    expect(isEnabled(tester, 'New'), isTrue);
    expect(isEnabled(tester, 'Open...'), isTrue);
  });

  testWidgets('the menu bar does not overflow on a very narrow screen', (
    tester,
  ) async {
    await pumpBar(tester, width: 280);

    expect(tester.takeException(), isNull);
    expect(find.text('Help'), findsOneWidget);
  });

  testWidgets('Edit menu toggles column-reordering mode', (tester) async {
    final controller = await pumpBar(tester, withDocument: true);

    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.ancestor(
        of: find.text('Reorder columns'),
        matching: find.byWidgetPredicate((widget) => widget is PopupMenuItem),
      ),
    );
    await tester.pumpAndSettle();
    expect(controller.isColumnReorderMode, isTrue);

    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.ancestor(
        of: find.text('Finish reordering columns'),
        matching: find.byWidgetPredicate((widget) => widget is PopupMenuItem),
      ),
    );
    await tester.pumpAndSettle();
    expect(controller.isColumnReorderMode, isFalse);
  });

  testWidgets('mobile top menus have 48 pixel touch targets and can scroll', (
    tester,
  ) async {
    await pumpBar(tester, width: 320, mobile: true);

    expect(tester.takeException(), isNull);
    final bar = find.byType(AppMenuBar);
    expect(tester.getSize(bar).height, 52);

    for (final menu in [
      'File',
      'Edit',
      'View',
      'Insert',
      'Data',
      'Tools',
      'Help',
    ]) {
      final trigger = find.byKey(ValueKey('menu-trigger-$menu'));
      expect(tester.getSize(trigger).height, greaterThanOrEqualTo(48));
    }

    final helpMenu = find.byKey(const ValueKey('menu-trigger-Help'));
    await tester.ensureVisible(helpMenu);
    await tester.pumpAndSettle();
    await tester.tap(helpMenu);
    await tester.pumpAndSettle();
    expect(find.text('About Excelence'), findsOneWidget);
  });
}

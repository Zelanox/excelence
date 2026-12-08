import 'package:flutter/foundation.dart';

import 'row_model.dart';

/// How a sheet is presented to ONE user: an optional search filter and an
/// optional sort. A view never changes the sheet's data - it only chooses
/// which rows are shown, and in what order.
///
/// Views are CLIENT-LOCAL by design. In a shared sheet, one person's sort
/// or filter must not rearrange anyone else's screen, and a sorted/filtered
/// row number must never be mistaken for a position in the real data. The
/// full rows always live in [SheetModel.allRows]; this class computes which
/// of them to show.
///
/// The ordering rules deliberately match the server's SortService, so the
/// order a user sees doesn't change depending on where it was computed:
/// within a column, numbers come first, then text (case-insensitive), then
/// blanks - and blanks are always last, whichever direction is chosen. In
/// descending order the number/text groups swap (text first), as in Excel.
@immutable
class SheetView {
  const SheetView({
    this.searchQuery = '',
    String? sortColumn,
    bool sortAscending = true,
    this.sortRules = const [],
  }) : _legacySortColumn = sortColumn,
       _legacySortAscending = sortAscending;

  static const SheetView none = SheetView();

  /// Rows are kept only if some cell contains this text (case-insensitive,
  /// literal - not a pattern). Empty / whitespace-only means "no filter".
  final String searchQuery;

  /// Sort keys in precedence order: each later rule breaks ties in earlier
  /// rules. The list is local to this user's view.
  final List<SortRule> sortRules;
  final String? _legacySortColumn;
  final bool _legacySortAscending;

  /// First key, kept for existing callers that display the primary sort.
  String? get sortColumn =>
      sortRules.isEmpty ? _legacySortColumn : sortRules.first.column;

  bool get sortAscending =>
      sortRules.isEmpty ? _legacySortAscending : sortRules.first.ascending;

  List<SortRule> get activeSortRules => sortRules.isNotEmpty
      ? sortRules
      : _legacySortColumn == null
      ? const []
      : [SortRule(column: _legacySortColumn, ascending: _legacySortAscending)];

  /// True when this view shows every row in the data's own order.
  bool get isIdentity => searchQuery.trim().isEmpty && sortColumn == null;

  SheetView withSearch(String query) {
    return SheetView(searchQuery: query, sortRules: activeSortRules);
  }

  SheetView withSort(String? column, {bool ascending = true}) {
    return SheetView(
      searchQuery: searchQuery,
      sortRules: column == null
          ? const []
          : [SortRule(column: column, ascending: ascending)],
    );
  }

  SheetView withSortRule(String column, {required bool ascending}) {
    final rules = List<SortRule>.of(activeSortRules);
    final index = rules.indexWhere((rule) => rule.column == column);
    final rule = SortRule(column: column, ascending: ascending);

    if (index < 0) {
      rules.add(rule);
    } else {
      rules[index] = rule;
    }

    return SheetView(searchQuery: searchQuery, sortRules: rules);
  }

  SheetView withoutSortRule(String column) {
    return SheetView(
      searchQuery: searchQuery,
      sortRules: [
        for (final rule in activeSortRules)
          if (rule.column != column) rule,
      ],
    );
  }

  SortRule? sortRuleFor(String column) {
    for (final rule in activeSortRules) {
      if (rule.column == column) return rule;
    }
    return null;
  }

  /// The indices into [rows] to show, in display order - or null when the
  /// view is the identity (every row, in order), so callers can skip the
  /// mapping entirely in the common case.
  ///
  /// A sort column that no longer exists (deleted or renamed) is ignored
  /// rather than failing.
  List<int>? apply(List<String> headers, List<RowModel> rows) {
    final query = searchQuery.trim().toLowerCase();
    final rules = [
      for (final rule in activeSortRules)
        if (headers.contains(rule.column)) rule,
    ];

    if (query.isEmpty && rules.isEmpty) {
      return null;
    }

    var indices = <int>[for (int i = 0; i < rows.length; i++) i];

    if (query.isNotEmpty) {
      indices = [
        for (final i in indices)
          if (_rowMatches(rows[i], query)) i,
      ];
    }

    if (rules.isNotEmpty) {
      indices = _sorted(indices, rows, headers, rules);
    }

    return indices;
  }

  static bool _rowMatches(RowModel row, String lowerCaseQuery) {
    for (final cell in row.cells) {
      if (cell.value.toLowerCase().contains(lowerCaseQuery)) {
        return true;
      }
    }

    return false;
  }

  static List<int> _sorted(
    List<int> indices,
    List<RowModel> rows,
    List<String> headers,
    List<SortRule> rules,
  ) {
    final columns = {
      for (final rule in rules) rule.column: headers.indexOf(rule.column),
    };
    final keys = <String, Map<int, _SortKey>>{
      for (final rule in rules)
        rule.column: {
          for (final i in indices)
            i: _SortKey.of(
              columns[rule.column]! < rows[i].cells.length
                  ? rows[i].cells[columns[rule.column]!].value
                  : '',
            ),
        },
    };

    final result = List<int>.of(indices);

    result.sort((a, b) {
      for (final rule in rules) {
        final keyA = keys[rule.column]![a]!;
        final keyB = keys[rule.column]![b]!;
        final byRank = _rank(
          keyA,
          rule.ascending,
        ).compareTo(_rank(keyB, rule.ascending));
        if (byRank != 0) return byRank;

        final within = _compareValues(keyA, keyB, rule.ascending);
        if (within != 0) return within;
      }

      // Dart's List.sort is not stable. The canonical row position keeps
      // rows with equal values in every key in their original order.
      return a.compareTo(b);
    });

    return result;
  }

  @override
  bool operator ==(Object other) {
    return other is SheetView &&
        other.searchQuery == searchQuery &&
        listEquals(other.activeSortRules, activeSortRules);
  }

  @override
  int get hashCode => Object.hash(searchQuery, Object.hashAll(activeSortRules));
}

@immutable
class SortRule {
  const SortRule({required this.column, required this.ascending});

  final String column;
  final bool ascending;

  @override
  bool operator ==(Object other) =>
      other is SortRule &&
      other.column == column &&
      other.ascending == ascending;

  @override
  int get hashCode => Object.hash(column, ascending);
}

/// A cell's sort classification: a number, text (lower-cased), or blank.
class _SortKey {
  const _SortKey._(this.kind, this.numberValue, this.textValue);

  static const int kindNumber = 0;
  static const int kindText = 1;
  static const int kindBlank = 2;

  static const _SortKey _blank = _SortKey._(kindBlank, 0, '');

  final int kind;
  final double numberValue;
  final String textValue;

  /// Classifies one cell's displayed value. Any text that parses as a
  /// finite number counts as a number (every value on the client is a
  /// string, so "25" and "7.5" must sort numerically); everything else
  /// non-blank is text.
  factory _SortKey.of(String raw) {
    final trimmed = raw.trim();

    if (trimmed.isEmpty) {
      return _blank;
    }

    final number = double.tryParse(trimmed);

    if (number != null && number.isFinite) {
      return _SortKey._(kindNumber, number, '');
    }

    return _SortKey._(kindText, 0, trimmed.toLowerCase());
  }
}

int _rank(_SortKey key, bool ascending) {
  switch (key.kind) {
    case _SortKey.kindBlank:
      return 2;
    case _SortKey.kindNumber:
      return ascending ? 0 : 1;
    default:
      return ascending ? 1 : 0;
  }
}

int _compareValues(_SortKey a, _SortKey b, bool ascending) {
  if (a.kind == _SortKey.kindNumber) {
    return ascending
        ? a.numberValue.compareTo(b.numberValue)
        : b.numberValue.compareTo(a.numberValue);
  }
  if (a.kind == _SortKey.kindText) {
    return ascending
        ? a.textValue.compareTo(b.textValue)
        : b.textValue.compareTo(a.textValue);
  }
  return 0;
}

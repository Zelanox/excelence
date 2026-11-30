import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../../core/api/api_client.dart';
import '../models/file_action_result.dart';
import '../models/sheet_appearance.dart';
import '../models/text_style_spec.dart';

/// One cell's own text-style overrides, in the coordinates of the grid as
/// returned (row/column of the visible, possibly filtered/sorted, view).
class CellStyleEntry {
  const CellStyleEntry({
    required this.row,
    required this.column,
    required this.style,
  });

  final int row;
  final int column;
  final TextStyleSpec style;
}

class SpreadsheetData {
  SpreadsheetData({
    required this.headers,
    required this.rows,
    required this.rowCount,
    required this.columnCount,
    this.columnWidths = const {},
    this.rowHeights = const {},
    this.isRtl = false,
    this.cellStyles = const [],
    this.textDefaults = TextStyleSpec.empty,
    this.appearance = SheetAppearance.empty,
    this.revision = 0,
    this.sheetId = '',
    this.rowIds = const [],
    this.columnIds = const [],
  });

  final List<String> headers;
  final List<Map<String, dynamic>> rows;
  final int rowCount;
  final int columnCount;
  final Map<String, double> columnWidths;
  final Map<String, double> rowHeights;
  final bool isRtl;
  final List<CellStyleEntry> cellStyles;
  final TextStyleSpec textDefaults;
  final SheetAppearance appearance;

  /// The server's operation-log revision this data matches (0 against a
  /// server that has none). A client that goes on to listen for live changes
  /// asks for everything after it.
  final int revision;

  /// The server's stable IDs: of the worksheet, and of each row and column
  /// (parallel to [rows] and [headers]). Empty against a server without them.
  final String sheetId;
  final List<String> rowIds;
  final List<String> columnIds;

  factory SpreadsheetData.fromJson(Map<String, dynamic> json) {
    final rawHeaders = json['headers'] as List<dynamic>? ?? [];
    final rawRows = json['rows'] as List<dynamic>? ?? [];
    final rawWidths = json['column_widths'] as Map<String, dynamic>? ?? {};
    final rawHeights = json['row_heights'] as Map<String, dynamic>? ?? {};
    final rawStyles = json['cell_styles'] as List<dynamic>? ?? [];
    final rawDefaults = json['text_defaults'] as Map<String, dynamic>? ?? {};
    final rawAppearance = json['appearance'] as Map<String, dynamic>? ?? {};

    return SpreadsheetData(
      headers: rawHeaders.map((header) => header.toString()).toList(),
      rows: rawRows.whereType<Map<String, dynamic>>().toList(),
      rowCount: json['row_count'] as int? ?? 0,
      columnCount: json['column_count'] as int? ?? 0,
      columnWidths: rawWidths.map(
        (key, value) => MapEntry(key, (value as num).toDouble()),
      ),
      rowHeights: rawHeights.map(
        (key, value) => MapEntry(key, (value as num).toDouble()),
      ),
      isRtl: json['rtl'] as bool? ?? false,
      cellStyles: [
        for (final entry in rawStyles.whereType<Map<String, dynamic>>())
          if (entry['row'] is int && entry['column'] is int)
            CellStyleEntry(
              row: entry['row'] as int,
              column: entry['column'] as int,
              style: TextStyleSpec.fromJson(
                entry['style'] as Map<String, dynamic>? ?? {},
              ),
            ),
      ],
      textDefaults: TextStyleSpec.fromJson(rawDefaults),
      appearance: SheetAppearance.fromJson(rawAppearance),
      revision: json['revision'] as int? ?? 0,
      sheetId: json['current_sheet_id']?.toString() ?? '',
      rowIds: _strings(json['row_ids']),
      columnIds: _strings(json['column_ids']),
    );
  }

  static List<String> _strings(Object? value) {
    if (value is! List<dynamic>) {
      return const [];
    }

    return [for (final item in value) item.toString()];
  }
}

/// The server's answer to a batch of operations (`POST /spreadsheet/ops`).
class OpsResult {
  const OpsResult({
    required this.accepted,
    this.revision = 0,
    this.duplicate = false,
    this.dropped = const [],
    this.code = '',
    this.message = '',
  });

  /// False when the whole batch was refused (see [code] and [message]).
  final bool accepted;

  /// The log revision the batch got (when accepted).
  final int revision;

  /// The same batch had been sent before; it was not applied again.
  final bool duplicate;

  /// Changes that were left out because somebody else had already deleted
  /// the row, column or sheet they were about.
  final List<Map<String, dynamic>> dropped;

  final String code;
  final String message;

  factory OpsResult.fromJson(Map<String, dynamic> json) {
    final rawDropped = json['dropped'] as List<dynamic>? ?? const [];

    return OpsResult(
      accepted: json['accepted'] == true,
      revision: json['revision'] as int? ?? 0,
      duplicate: json['duplicate'] == true,
      dropped: [
        for (final item in rawDropped)
          if (item is Map<String, dynamic>) item,
      ],
      code: json['code']?.toString() ?? '',
      message: json['message']?.toString() ?? '',
    );
  }
}

/// The response shape for every sheet-management endpoint (switch, add,
/// delete, rename) - deliberately lighter than [SpreadsheetData]. These
/// endpoints only report which worksheets exist and which is now active;
/// they never include grid data (headers/rows), so switching sheets
/// always needs a separate loadData() call to fetch the newly-active
/// sheet's actual content.
class SheetsData {
  SheetsData({
    required this.sheetNames,
    required this.currentSheet,
    this.sheetIds = const [],
  });

  final List<String> sheetNames;
  final List<String> sheetIds;
  final String currentSheet;

  factory SheetsData.fromJson(Map<String, dynamic> json) {
    final rawSheets = json['sheets'] as List<dynamic>? ?? [];
    final rawSheetIds = json['sheet_ids'] as List<dynamic>? ?? [];

    return SheetsData(
      sheetNames: rawSheets.map((name) => name.toString()).toList(),
      sheetIds: rawSheetIds.map((id) => id.toString()).toList(),
      currentSheet: json['current_sheet']?.toString() ?? '',
    );
  }

  String? idForName(String name) {
    final index = sheetNames.indexOf(name);
    return index >= 0 && index < sheetIds.length ? sheetIds[index] : null;
  }
}

/// One level of the server-side documents tree, as returned by
/// GET /documents/browse - the subfolders and .xlsx files sitting
/// directly inside [folder] (not recursive). Powers the file-explorer
/// dialog's navigation; [folder] echoes back the path that was browsed
/// so the dialog can update its breadcrumb after a navigation call.
class FolderEntries {
  FolderEntries({
    required this.folder,
    required this.folders,
    required this.documents,
  });

  final String folder;
  final List<String> folders;
  final List<String> documents;

  factory FolderEntries.fromJson(Map<String, dynamic> json) {
    final rawFolders = json['folders'] as List<dynamic>? ?? [];
    final rawDocuments = json['documents'] as List<dynamic>? ?? [];

    return FolderEntries(
      folder: json['folder']?.toString() ?? '',
      folders: rawFolders.map((name) => name.toString()).toList(),
      documents: rawDocuments.map((name) => name.toString()).toList(),
    );
  }
}

class SpreadsheetService {
  SpreadsheetService(this._api);

  final ApiClient _api;

  void Function(int revision)? _onOwnRevision;

  /// The id this client identifies itself with (`X-Client-Id`); the server
  /// stamps it on every change it logs.
  String get clientId => _api.clientId;

  /// Lets live collaboration see two things without every call site having
  /// to cooperate: the log revision that each of this client's own changes
  /// got (`onOwnRevision`; reading data does not count), and when a request
  /// that can change the document starts and finishes.
  void trackLive({
    void Function(int revision)? onOwnRevision,
    void Function()? onWriteStarted,
    void Function()? onWriteFinished,
    void Function()? onSessionLost,
  }) {
    _onOwnRevision = onOwnRevision;
    _api.onSessionLost = onSessionLost;
    _api.onWriteStarted = onWriteStarted;
    _api.onWriteFinished = onWriteFinished;
  }

  /// Opens (joins) [filename]. The server hands back a session id, which is
  /// remembered on the API client so every later request is for this
  /// document; a server without sessions returns none and nothing changes.
  Future<void> openDocument(String filename) async {
    // A previous document's session must not ride along on this request.
    _api.documentSession = null;

    final response = await _api.post(
      '/documents/open',
      body: {'filename': filename},
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(
        'Failed to open document: '
        '${response.statusCode} ${response.body}',
      );
    }

    final json = jsonDecode(response.body) as Map<String, dynamic>;

    if (json['success'] != true) {
      throw Exception(
        json['message']?.toString().isNotEmpty == true
            ? json['message'].toString()
            : 'Failed to open document.',
      );
    }

    _api.documentSession = json['session'] as String?;
  }

  Future<void> createDocument(String filename) async {
    _api.documentSession = null;

    final response = await _api.post(
      '/documents/create',
      body: {'filename': filename},
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(
        'Failed to create document: '
        '${response.statusCode} ${response.body}',
      );
    }

    final json = jsonDecode(response.body) as Map<String, dynamic>;

    if (json['success'] != true) {
      throw Exception(
        json['message']?.toString().isNotEmpty == true
            ? json['message'].toString()
            : 'Failed to create document.',
      );
    }

    _api.documentSession = json['session'] as String?;
  }

  /// Uploads [bytes] (an already-complete .xlsx file's raw content,
  /// e.g. from a device file picker) to the backend's documents root
  /// under [filename]'s own name - matches POST /documents/upload,
  /// which always saves to the root and overwrites any existing file
  /// with the same name. Doesn't open the file as the active document;
  /// call loadDocument(filename) afterward if the caller wants that.
  Future<void> uploadDocument(String filename, List<int> bytes) async {
    final response = await _api.uploadFile(
      '/documents/upload',
      bytes: bytes,
      filename: filename,
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(
        'Failed to upload document: '
        '${response.statusCode} ${response.body}',
      );
    }

    final json = jsonDecode(response.body) as Map<String, dynamic>;

    if (json['success'] != true) {
      throw Exception(
        json['message']?.toString().isNotEmpty == true
            ? json['message'].toString()
            : 'Failed to upload document.',
      );
    }
  }

  /// Lists the subfolders and .xlsx files directly inside [folder] (a
  /// path relative to the backend's documents root; empty string means
  /// the root itself) - powers the file-explorer dialog's navigation.
  Future<FolderEntries> browseFolder(String folder) async {
    final response = await _api.get(
      '/documents/browse?path=${Uri.encodeQueryComponent(folder)}',
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(
        'Failed to browse folder: '
        '${response.statusCode} ${response.body}',
      );
    }

    final json = jsonDecode(response.body) as Map<String, dynamic>;

    if (json['success'] != true) {
      throw Exception(
        json['message']?.toString().isNotEmpty == true
            ? json['message'].toString()
            : 'Failed to browse folder.',
      );
    }

    return FolderEntries.fromJson(json);
  }

  Future<SpreadsheetData> loadData() async {
    final response = await _api.get('/spreadsheet/data');

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(
        'Failed to load spreadsheet data: '
        '${response.statusCode} ${response.body}',
      );
    }

    final json = jsonDecode(response.body) as Map<String, dynamic>;

    if (json['success'] != true) {
      throw Exception(
        json['message']?.toString().isNotEmpty == true
            ? json['message'].toString()
            : 'Failed to load spreadsheet data.',
      );
    }

    return SpreadsheetData.fromJson(json);
  }

  /// The answer to one of this client's own changes.
  SpreadsheetData _parsedAfterWrite(Map<String, dynamic> json) {
    final data = SpreadsheetData.fromJson(json);
    _onOwnRevision?.call(data.revision);
    return data;
  }

  /// Fetches the workbook's available worksheet names and which one is
  /// currently active. Read-only - unlike setActiveSheet/addSheet/etc,
  /// this never changes anything server-side.
  Future<SheetsData> sheets() async {
    final response = await _api.get('/spreadsheet/sheets');

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(
        'Failed to load sheet list: '
        '${response.statusCode} ${response.body}',
      );
    }

    final json = jsonDecode(response.body) as Map<String, dynamic>;

    if (json['success'] != true) {
      throw Exception(
        json['message']?.toString().isNotEmpty == true
            ? json['message'].toString()
            : 'Failed to load sheet list.',
      );
    }

    return SheetsData.fromJson(json);
  }

  /// Shared POST + response handling for the row/column edit endpoints,
  /// which all return the same SpreadsheetEditResponse shape (success,
  /// message, headers, rows, row_count, column_count) after applying
  /// their change.
  Future<SpreadsheetData> _postEdit(
    String endpoint, {
    required Map<String, dynamic> body,
    required String failureMessage,
  }) async {
    final response = await _api.post(endpoint, body: body);

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(
        '$failureMessage: ${response.statusCode} ${response.body}',
      );
    }

    final json = jsonDecode(response.body) as Map<String, dynamic>;

    if (json['success'] != true) {
      throw Exception(
        json['message']?.toString().isNotEmpty == true
            ? json['message'].toString()
            : failureMessage,
      );
    }

    return _parsedAfterWrite(json);
  }

  /// Shared POST + response handling for the sheet-management endpoints
  /// (switch/add/delete/rename), which all return the same lighter
  /// SheetsData shape (success, message, sheets, current_sheet) - no grid
  /// data, unlike _postEdit's SpreadsheetEditResponse.
  Future<SheetsData> _postSheets(
    String endpoint, {
    required Map<String, dynamic> body,
    required String failureMessage,
  }) async {
    final response = await _api.post(endpoint, body: body);

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(
        '$failureMessage: ${response.statusCode} ${response.body}',
      );
    }

    final json = jsonDecode(response.body) as Map<String, dynamic>;

    if (json['success'] != true) {
      throw Exception(
        json['message']?.toString().isNotEmpty == true
            ? json['message'].toString()
            : failureMessage,
      );
    }

    return SheetsData.fromJson(json);
  }

  /// Asks the server to save the document. With [auto] (the autosave timer)
  /// the server only takes note: it saves once for everybody at a sensible
  /// time (see backend/save_scheduler.py) and answers at once. Without it
  /// (the Save command) the file is written before this returns.
  Future<void> saveDocument({bool auto = false}) async {
    final response = await _api.post(
      auto ? '/documents/save?auto=true' : '/documents/save',
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(
        'Failed to save document: '
        '${response.statusCode} ${response.body}',
      );
    }

    final json = jsonDecode(response.body) as Map<String, dynamic>;

    if (json['success'] != true) {
      throw Exception(
        json['message']?.toString().isNotEmpty == true
            ? json['message'].toString()
            : 'Failed to save document.',
      );
    }
  }

  /// Leaves the shared document this client is in (a no-op if it isn't in
  /// one). When the last person leaves, the server saves and releases it.
  /// Best effort: failing to say goodbye must never block what the user is
  /// doing next - the server drops silent clients on its own.
  Future<void> closeDocument() async {
    if (_api.documentSession == null) {
      return;
    }

    try {
      await _api.post('/documents/close');
    } catch (_) {
      // Ignored on purpose; see above.
    } finally {
      _api.documentSession = null;
    }
  }

  // ------------------------------------------------------------
  // File menu actions on the open document
  // ------------------------------------------------------------

  /// Saves the open document, then copies it to [newName]. The copy is not
  /// opened; the caller does that.
  Future<FileActionResult> saveAs(String newName) {
    return _fileAction(
      '/documents/save-as',
      body: {'new_name': newName},
      nameKey: 'new_name',
    );
  }

  /// Renames the open document (only possible while this client is alone in
  /// it). On success the server has closed the document: open the new name
  /// next.
  Future<FileActionResult> renameOpen(String newName) async {
    final result = await _fileAction(
      '/documents/rename-open',
      body: {'new_name': newName},
      nameKey: 'new_name',
    );

    if (result.ok) {
      _api.documentSession = null;
    }

    return result;
  }

  /// Deletes the open document (only possible while this client is alone in
  /// it). On success the server has closed it.
  Future<FileActionResult> deleteOpen() async {
    final result = await _fileAction(
      '/documents/delete-open',
      nameKey: 'filename',
    );

    if (result.ok) {
      _api.documentSession = null;
    }

    return result;
  }

  /// Posts a File menu action and turns every outcome into a result with a
  /// message the user can read; the technical detail goes to the log.
  Future<FileActionResult> _fileAction(
    String path, {
    Map<String, dynamic>? body,
    required String nameKey,
  }) async {
    try {
      final response = await _api.post(path, body: body);

      if (response.statusCode == 409) {
        return const FileActionResult.failure(
          'This document is no longer open on the server. Open it again.',
        );
      }

      if (response.statusCode < 200 || response.statusCode >= 300) {
        debugPrint(
          '[SpreadsheetService] $path failed: '
          '${response.statusCode} ${response.body}',
        );

        return FileActionResult.failure(
          'The server could not complete that '
          '(error ${response.statusCode}). Try again.',
        );
      }

      final decoded = jsonDecode(response.body);

      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('expected a JSON object');
      }

      final json = decoded;

      if (json['success'] != true) {
        final message = json['message']?.toString() ?? '';

        return FileActionResult.failure(
          message.isNotEmpty
              ? message
              : 'The server did not accept that. Try again.',
        );
      }

      return FileActionResult.success(name: json[nameKey]?.toString() ?? '');
    } on FormatException catch (error) {
      debugPrint('[SpreadsheetService] $path: unreadable answer: $error');

      return const FileActionResult.failure(
        'The server sent an answer that could not be read. Try again.',
      );
    } catch (error) {
      debugPrint('[SpreadsheetService] $path: $error');

      return const FileActionResult.failure(
        "Can't reach the server. Check the connection and try again.",
      );
    }
  }

  Future<void> reloadDocument() async {}

  /// Filters the active worksheet's visible rows to those matching
  /// [query]. Row-filtering search, not cell highlighting - matching rows
  /// stay, everything else drops out of the response until cleared.
  Future<SpreadsheetData> search(String query) {
    return _postEdit(
      '/spreadsheet/search',
      body: {'text': query},
      failureMessage: 'Failed to search',
    );
  }

  /// Clears the active search filter, restoring every row.
  Future<SpreadsheetData> clearSearch() {
    return _postEdit(
      '/spreadsheet/search/clear',
      body: const {},
      failureMessage: 'Failed to clear search',
    );
  }

  /// Sorts the active worksheet's visible rows by a single column - the
  /// backend supports multi-level sort (a list of {column, ascending}
  /// rules), but the header-click UI only ever drives one rule at a time,
  /// so this wraps that as a single-rule list rather than exposing the
  /// full multi-level shape to callers that don't need it.
  Future<SpreadsheetData> sort({
    required String column,
    required bool ascending,
  }) {
    return _postEdit(
      '/spreadsheet/sort',
      body: {
        'rules': [
          {'column': column, 'ascending': ascending},
        ],
      },
      failureMessage: 'Failed to sort',
    );
  }

  /// Clears the active sort, restoring the sheet's natural row order.
  Future<SpreadsheetData> clearSort() {
    return _postEdit(
      '/spreadsheet/sort/clear',
      body: const {},
      failureMessage: 'Failed to clear sort',
    );
  }

  /// Persists a single cell edit to the backend. The response's fresh
  /// grid data is intentionally discarded here (see
  /// [SpreadsheetController._persistCellEdits]) - callers only care
  /// whether the save succeeded, not the echoed sheet snapshot.
  Future<void> editCell({
    required int row,
    required int column,
    required String value,
  }) {
    return _postEdit(
      '/spreadsheet/edit-cell',
      body: {'row': row, 'column': column, 'value': value},
      failureMessage: 'Failed to save cell edit',
    );
  }

  /// Inserts a new row at [index] (zero-based). If [index] is omitted,
  /// the backend appends the row at the end.
  Future<SpreadsheetData> insertRow({int? index}) {
    return _postEdit(
      '/spreadsheet/rows/insert',
      body: {'index': ?index},
      failureMessage: 'Failed to insert row',
    );
  }

  /// Deletes the row at [index] (zero-based).
  Future<SpreadsheetData> deleteRow({required int index}) {
    return _postEdit(
      '/spreadsheet/rows/delete',
      body: {'index': index},
      failureMessage: 'Failed to delete row',
    );
  }

  /// Inserts a new column named [name] at [index] (zero-based). If
  /// [index] is omitted, the backend appends the column at the end.
  Future<SpreadsheetData> insertColumn({required String name, int? index}) {
    return _postEdit(
      '/spreadsheet/columns/insert',
      body: {'name': name, 'index': ?index},
      failureMessage: 'Failed to insert column',
    );
  }

  /// Deletes the column named [name]. The backend identifies columns by
  /// their header name, not by letter/index.
  Future<SpreadsheetData> deleteColumn({required String name}) {
    return _postEdit(
      '/spreadsheet/columns/delete',
      body: {'name': name},
      failureMessage: 'Failed to delete column',
    );
  }

  /// Renames the column currently named [oldName] to [newName]. The
  /// backend rejects this (success: false) if [oldName] doesn't exist, if
  /// [newName] is blank, or if [newName] collides with another existing
  /// header.
  Future<SpreadsheetData> renameColumn({
    required String oldName,
    required String newName,
  }) {
    return _postEdit(
      '/spreadsheet/columns/rename',
      body: {'old_name': oldName, 'new_name': newName},
      failureMessage: 'Failed to rename column',
    );
  }

  /// Sets the column named [name]'s display width. The backend rejects
  /// this (success: false) if [name] doesn't exist or [width] is out of
  /// its sane bounds (see backend Sheet.set_column_width).
  Future<SpreadsheetData> setColumnWidth({
    required String name,
    required double width,
  }) {
    return _postEdit(
      '/spreadsheet/columns/width',
      body: {'name': name, 'width': width},
      failureMessage: 'Failed to update column width',
    );
  }

  /// Sets the display height of the row named by [rowId].
  Future<SpreadsheetData> setRowHeight({
    required String rowId,
    required double height,
  }) {
    return _postEdit(
      '/spreadsheet/rows/height',
      body: {'row_id': rowId, 'height': height},
      failureMessage: 'Failed to update row height',
    );
  }

  /// Sends a batch of operations addressed by row, column and sheet IDs (see
  /// docs/COLLABORATION.md). Always answers (a refusal is [OpsResult] with
  /// `accepted` false); throws only when the server can't be reached or
  /// answers with an HTTP error.
  Future<OpsResult> submitOps(Map<String, dynamic> batch) async {
    final response = await _api.post('/spreadsheet/ops', body: batch);

    if (response.statusCode != 200) {
      throw Exception(
        'Failed to send changes: ${response.statusCode} ${response.body}',
      );
    }

    final result = OpsResult.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );

    if (result.accepted) {
      _onOwnRevision?.call(result.revision);
    }

    return result;
  }

  /// Updates several cells in ONE request (applied as a single undoable
  /// step on the backend). Rows are rows of the grid as currently shown.
  Future<SpreadsheetData> editCells(
    List<({int row, int column, String value})> edits,
  ) {
    return _postEdit(
      '/spreadsheet/edit-cells',
      body: {
        'edits': [
          for (final edit in edits)
            {'row': edit.row, 'column': edit.column, 'value': edit.value},
        ],
      },
      failureMessage: 'Failed to update cells',
    );
  }

  /// Adds a row at the end of the data with [value] in its first cell, as
  /// one atomic, undoable backend operation. Safe while a sort or filter
  /// is active (unlike inserting a row and then editing "the last row",
  /// which can't be addressed reliably in a sorted or filtered view).
  Future<SpreadsheetData> appendRow(String value) {
    return _postEdit(
      '/spreadsheet/rows/append',
      body: {'value': value},
      failureMessage: 'Failed to add row',
    );
  }

  /// Undoes the backend's most recent content change. Fails (throws) if
  /// the backend has nothing to undo.
  Future<SpreadsheetData> undo() {
    return _postEdit(
      '/spreadsheet/undo',
      body: const {},
      failureMessage: 'Failed to undo',
    );
  }

  /// Redoes the backend's most recently undone change.
  Future<SpreadsheetData> redo() {
    return _postEdit(
      '/spreadsheet/redo',
      body: const {},
      failureMessage: 'Failed to redo',
    );
  }

  /// Sets or clears text-style fields on a rectangle of cells (inclusive,
  /// in the visible grid's coordinates). [style] holds the fields to set
  /// (backend snake_case names); [reset] names fields to return to
  /// "inherit from the sheet default".
  Future<SpreadsheetData> setCellStyle({
    required int startRow,
    required int startColumn,
    required int endRow,
    required int endColumn,
    required Map<String, dynamic> style,
    required List<String> reset,
  }) {
    return _postEdit(
      '/spreadsheet/cells/style',
      body: {
        'start_row': startRow,
        'start_column': startColumn,
        'end_row': endRow,
        'end_column': endColumn,
        'style': style,
        'reset': reset,
      },
      failureMessage: 'Failed to update cell formatting',
    );
  }

  /// Sets or clears text-style fields on several rectangles of CANONICAL
  /// cells in one request (one undo step on the server). Used because a
  /// selection of shown rows may be scattered through the data when the
  /// client has a sort or filter in place.
  Future<SpreadsheetData> setCellStyles({
    required List<({int startRow, int startColumn, int endRow, int endColumn})>
    ranges,
    required Map<String, dynamic> style,
    required List<String> reset,
  }) {
    return _postEdit(
      '/spreadsheet/cells/styles',
      body: {
        'ranges': [
          for (final range in ranges)
            {
              'start_row': range.startRow,
              'start_column': range.startColumn,
              'end_row': range.endRow,
              'end_column': range.endColumn,
            },
        ],
        'style': style,
        'reset': reset,
      },
      failureMessage: 'Failed to update cell formatting',
    );
  }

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
  }) {
    return _postEdit(
      '/spreadsheet/cells/style-patches',
      body: {
        'patches': [
          for (final patch in patches)
            {
              'start_row': patch.startRow,
              'start_column': patch.startColumn,
              'end_row': patch.endRow,
              'end_column': patch.endColumn,
              'style': patch.style,
              'reset': patch.reset,
            },
        ],
      },
      failureMessage: 'Failed to update cell formatting',
    );
  }

  /// Sets or clears the active worksheet's grid color / alternating rows.
  Future<SpreadsheetData> setAppearance({
    required Map<String, dynamic> style,
    required List<String> reset,
  }) {
    return _postEdit(
      '/spreadsheet/appearance',
      body: {'style': style, 'reset': reset},
      failureMessage: 'Failed to update sheet appearance',
    );
  }

  /// Sets or clears fields of the active worksheet's default text style.
  Future<SpreadsheetData> setTextDefaults({
    required Map<String, dynamic> style,
    required List<String> reset,
  }) {
    return _postEdit(
      '/spreadsheet/text-defaults',
      body: {'style': style, 'reset': reset},
      failureMessage: 'Failed to update default text style',
    );
  }

  /// Sets the active worksheet's right-to-left direction.
  Future<SpreadsheetData> setRtl({required bool rtl}) {
    return _postEdit(
      '/spreadsheet/rtl',
      body: {'rtl': rtl},
      failureMessage: 'Failed to update sheet direction',
    );
  }

  /// Switches the active worksheet to [sheetName]. Callers must follow
  /// this with loadData() to fetch the newly-active sheet's actual grid
  /// content - this call alone only updates which sheet is active.
  Future<SheetsData> setActiveSheet(String sheetName) {
    return _postSheets(
      '/spreadsheet/sheet',
      body: {'sheet_name': sheetName},
      failureMessage: 'Failed to switch sheet',
    );
  }

  /// Creates a new worksheet named [name] and makes it active. Like
  /// [setActiveSheet], callers must follow this with loadData() to fetch
  /// the new (empty) sheet's grid content.
  Future<SheetsData> addSheet(String name) {
    return _postSheets(
      '/spreadsheet/sheets/add',
      body: {'name': name},
      failureMessage: 'Failed to add sheet',
    );
  }

  /// Deletes the worksheet named [name]. The backend refuses (success:
  /// false) to delete the last remaining sheet in a workbook - a workbook
  /// must always have at least one sheet.
  Future<SheetsData> deleteSheet(String name) {
    return _postSheets(
      '/spreadsheet/sheets/delete',
      body: {'name': name},
      failureMessage: 'Failed to delete sheet',
    );
  }

  /// Renames the worksheet currently named [oldName] to [newName].
  /// Renaming does not change which sheet is active.
  Future<SheetsData> renameSheet({
    required String oldName,
    required String newName,
  }) {
    return _postSheets(
      '/spreadsheet/sheets/rename',
      body: {'old_name': oldName, 'new_name': newName},
      failureMessage: 'Failed to rename sheet',
    );
  }
}

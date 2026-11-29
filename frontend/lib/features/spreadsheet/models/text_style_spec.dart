import 'package:flutter/foundation.dart';

/// A PARTIAL text style: every field is optional, and null means "not set
/// here - inherit". Used at two levels, mirroring the backend's CellStyle:
///
///  * [SheetModel.textDefaults] - the sheet-wide default text style.
///  * [CellModel.style] - a cell's own overrides on top of that default.
///
/// A cell is drawn with its overrides merged over the sheet default
/// ([mergedOver]); anything still unset after that falls through to the
/// grid's built-in text style.
///
/// Despite the name it also carries the cell FILL ([background]) - fill and
/// font are applied, defaulted and undone together, so they share one type.
///
/// Field names in [toJson]/[fromJson] are the backend's snake_case names,
/// and [bold]..[color] are also the keys used in a "reset" set - see
/// [fieldBold] etc.
@immutable
class TextStyleSpec {
  const TextStyleSpec({
    this.bold,
    this.italic,
    this.underline,
    this.strikethrough,
    this.fontFamily,
    this.fontSize,
    this.color,
    this.background,
    this.horizontalAlignment,
    this.verticalAlignment,
    this.numberFormat,
  });

  static const TextStyleSpec empty = TextStyleSpec();

  /// A [background] of this value means "explicitly no fill" - distinct
  /// from null (inherit the sheet default / stripes).
  static const String noFill = 'NONE';

  static const String fieldBold = 'bold';
  static const String fieldItalic = 'italic';
  static const String fieldUnderline = 'underline';
  static const String fieldStrikethrough = 'strikethrough';
  static const String fieldFontFamily = 'font_family';
  static const String fieldFontSize = 'font_size';
  static const String fieldColor = 'color';
  static const String fieldBackground = 'background';
  static const String fieldHorizontalAlignment = 'horizontal_alignment';
  static const String fieldVerticalAlignment = 'vertical_alignment';
  static const String fieldNumberFormat = 'number_format';

  static const Set<String> allFields = {
    fieldBold,
    fieldItalic,
    fieldUnderline,
    fieldStrikethrough,
    fieldFontFamily,
    fieldFontSize,
    fieldColor,
    fieldBackground,
    fieldHorizontalAlignment,
    fieldVerticalAlignment,
    fieldNumberFormat,
  };

  static const Set<String> fontFields = {
    fieldBold,
    fieldItalic,
    fieldUnderline,
    fieldStrikethrough,
    fieldFontFamily,
    fieldFontSize,
    fieldColor,
    fieldBackground,
  };

  final bool? bold;
  final bool? italic;
  final bool? underline;
  final bool? strikethrough;
  final String? fontFamily;
  final double? fontSize;

  /// "RRGGBB", upper-case, no leading "#" (the backend's format).
  final String? color;

  /// Cell fill: "RRGGBB", or [noFill].
  final String? background;

  /// One of general, left, center, or right.
  final String? horizontalAlignment;

  /// One of top, center, or bottom.
  final String? verticalAlignment;

  /// One of general, number, percent, currency, date, or text.
  final String? numberFormat;

  bool get isEmpty =>
      bold == null &&
      italic == null &&
      underline == null &&
      strikethrough == null &&
      fontFamily == null &&
      fontSize == null &&
      color == null &&
      background == null &&
      horizontalAlignment == null &&
      verticalAlignment == null &&
      numberFormat == null;

  /// Tolerant of missing/odd values - never throws on server data.
  factory TextStyleSpec.fromJson(Map<String, dynamic> json) {
    bool? asBool(Object? value) => value is bool ? value : null;

    return TextStyleSpec(
      bold: asBool(json[fieldBold]),
      italic: asBool(json[fieldItalic]),
      underline: asBool(json[fieldUnderline]),
      strikethrough: asBool(json[fieldStrikethrough]),
      fontFamily: json[fieldFontFamily] is String
          ? json[fieldFontFamily] as String
          : null,
      fontSize: json[fieldFontSize] is num
          ? (json[fieldFontSize] as num).toDouble()
          : null,
      color: json[fieldColor] is String ? json[fieldColor] as String : null,
      background: json[fieldBackground] is String
          ? json[fieldBackground] as String
          : null,
      horizontalAlignment: _validHorizontalAlignment(
        json[fieldHorizontalAlignment],
      ),
      verticalAlignment: _validVerticalAlignment(json[fieldVerticalAlignment]),
      numberFormat: _validNumberFormat(json[fieldNumberFormat]),
    );
  }

  static String? _validHorizontalAlignment(Object? value) {
    return value is String &&
            const {'general', 'left', 'center', 'right'}.contains(value)
        ? value
        : null;
  }

  static String? _validVerticalAlignment(Object? value) {
    return value is String && const {'top', 'center', 'bottom'}.contains(value)
        ? value
        : null;
  }

  static String? _validNumberFormat(Object? value) {
    return value is String &&
            const {
              'general',
              'number',
              'percent',
              'currency',
              'date',
              'text',
            }.contains(value)
        ? value
        : null;
  }

  /// Only the fields that are set - an empty style is `{}`.
  Map<String, dynamic> toJson() {
    return {
      if (bold != null) fieldBold: bold,
      if (italic != null) fieldItalic: italic,
      if (underline != null) fieldUnderline: underline,
      if (strikethrough != null) fieldStrikethrough: strikethrough,
      if (fontFamily != null) fieldFontFamily: fontFamily,
      if (fontSize != null) fieldFontSize: fontSize,
      if (color != null) fieldColor: color,
      if (background != null) fieldBackground: background,
      if (horizontalAlignment != null)
        fieldHorizontalAlignment: horizontalAlignment,
      if (verticalAlignment != null) fieldVerticalAlignment: verticalAlignment,
      if (numberFormat != null) fieldNumberFormat: numberFormat,
    };
  }

  /// This style's set fields win; unset ones fall back to [base].
  TextStyleSpec mergedOver(TextStyleSpec base) {
    return TextStyleSpec(
      bold: bold ?? base.bold,
      italic: italic ?? base.italic,
      underline: underline ?? base.underline,
      strikethrough: strikethrough ?? base.strikethrough,
      fontFamily: fontFamily ?? base.fontFamily,
      fontSize: fontSize ?? base.fontSize,
      color: color ?? base.color,
      background: background ?? base.background,
      horizontalAlignment: horizontalAlignment ?? base.horizontalAlignment,
      verticalAlignment: verticalAlignment ?? base.verticalAlignment,
      numberFormat: numberFormat ?? base.numberFormat,
    );
  }

  /// A copy with [set]'s fields applied and every field named in [reset]
  /// cleared back to "inherit". Mirrors the backend's apply_patch, so the
  /// optimistic local update and the persisted result agree.
  TextStyleSpec applied(TextStyleSpec set, {Set<String> reset = const {}}) {
    final merged = set.mergedOver(this);

    return TextStyleSpec(
      bold: reset.contains(fieldBold) ? null : merged.bold,
      italic: reset.contains(fieldItalic) ? null : merged.italic,
      underline: reset.contains(fieldUnderline) ? null : merged.underline,
      strikethrough: reset.contains(fieldStrikethrough)
          ? null
          : merged.strikethrough,
      fontFamily: reset.contains(fieldFontFamily) ? null : merged.fontFamily,
      fontSize: reset.contains(fieldFontSize) ? null : merged.fontSize,
      color: reset.contains(fieldColor) ? null : merged.color,
      background: reset.contains(fieldBackground) ? null : merged.background,
      horizontalAlignment: reset.contains(fieldHorizontalAlignment)
          ? null
          : merged.horizontalAlignment,
      verticalAlignment: reset.contains(fieldVerticalAlignment)
          ? null
          : merged.verticalAlignment,
      numberFormat: reset.contains(fieldNumberFormat)
          ? null
          : merged.numberFormat,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is TextStyleSpec &&
        other.bold == bold &&
        other.italic == italic &&
        other.underline == underline &&
        other.strikethrough == strikethrough &&
        other.fontFamily == fontFamily &&
        other.fontSize == fontSize &&
        other.color == color &&
        other.background == background &&
        other.horizontalAlignment == horizontalAlignment &&
        other.verticalAlignment == verticalAlignment &&
        other.numberFormat == numberFormat;
  }

  @override
  int get hashCode => Object.hash(
    bold,
    italic,
    underline,
    strikethrough,
    fontFamily,
    fontSize,
    color,
    background,
    horizontalAlignment,
    verticalAlignment,
    numberFormat,
  );

  @override
  String toString() => 'TextStyleSpec(${toJson()})';
}

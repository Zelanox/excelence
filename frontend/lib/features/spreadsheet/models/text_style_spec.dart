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
    this.borderTopStyle,
    this.borderTopColor,
    this.borderRightStyle,
    this.borderRightColor,
    this.borderBottomStyle,
    this.borderBottomColor,
    this.borderLeftStyle,
    this.borderLeftColor,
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
  static const String fieldBorderTopStyle = 'border_top_style';
  static const String fieldBorderTopColor = 'border_top_color';
  static const String fieldBorderRightStyle = 'border_right_style';
  static const String fieldBorderRightColor = 'border_right_color';
  static const String fieldBorderBottomStyle = 'border_bottom_style';
  static const String fieldBorderBottomColor = 'border_bottom_color';
  static const String fieldBorderLeftStyle = 'border_left_style';
  static const String fieldBorderLeftColor = 'border_left_color';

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
    fieldBorderTopStyle,
    fieldBorderTopColor,
    fieldBorderRightStyle,
    fieldBorderRightColor,
    fieldBorderBottomStyle,
    fieldBorderBottomColor,
    fieldBorderLeftStyle,
    fieldBorderLeftColor,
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

  final String? borderTopStyle;
  final String? borderTopColor;
  final String? borderRightStyle;
  final String? borderRightColor;
  final String? borderBottomStyle;
  final String? borderBottomColor;
  final String? borderLeftStyle;
  final String? borderLeftColor;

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
      numberFormat == null &&
      borderTopStyle == null &&
      borderTopColor == null &&
      borderRightStyle == null &&
      borderRightColor == null &&
      borderBottomStyle == null &&
      borderBottomColor == null &&
      borderLeftStyle == null &&
      borderLeftColor == null;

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
      borderTopStyle: _validBorderStyle(json[fieldBorderTopStyle]),
      borderTopColor: _validBorderColor(json[fieldBorderTopColor]),
      borderRightStyle: _validBorderStyle(json[fieldBorderRightStyle]),
      borderRightColor: _validBorderColor(json[fieldBorderRightColor]),
      borderBottomStyle: _validBorderStyle(json[fieldBorderBottomStyle]),
      borderBottomColor: _validBorderColor(json[fieldBorderBottomColor]),
      borderLeftStyle: _validBorderStyle(json[fieldBorderLeftStyle]),
      borderLeftColor: _validBorderColor(json[fieldBorderLeftColor]),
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

  static String? _validBorderStyle(Object? value) {
    return value is String && const {'thin', 'medium', 'none'}.contains(value)
        ? value
        : null;
  }

  static String? _validBorderColor(Object? value) {
    if (value is! String) {
      return null;
    }

    final normalized = value.replaceFirst('#', '').toUpperCase();
    return RegExp(r'^[0-9A-F]{6}$').hasMatch(normalized) ? normalized : null;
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
      if (borderTopStyle != null) fieldBorderTopStyle: borderTopStyle,
      if (borderTopColor != null) fieldBorderTopColor: borderTopColor,
      if (borderRightStyle != null) fieldBorderRightStyle: borderRightStyle,
      if (borderRightColor != null) fieldBorderRightColor: borderRightColor,
      if (borderBottomStyle != null) fieldBorderBottomStyle: borderBottomStyle,
      if (borderBottomColor != null) fieldBorderBottomColor: borderBottomColor,
      if (borderLeftStyle != null) fieldBorderLeftStyle: borderLeftStyle,
      if (borderLeftColor != null) fieldBorderLeftColor: borderLeftColor,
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
      borderTopStyle: borderTopStyle ?? base.borderTopStyle,
      borderTopColor: borderTopColor ?? base.borderTopColor,
      borderRightStyle: borderRightStyle ?? base.borderRightStyle,
      borderRightColor: borderRightColor ?? base.borderRightColor,
      borderBottomStyle: borderBottomStyle ?? base.borderBottomStyle,
      borderBottomColor: borderBottomColor ?? base.borderBottomColor,
      borderLeftStyle: borderLeftStyle ?? base.borderLeftStyle,
      borderLeftColor: borderLeftColor ?? base.borderLeftColor,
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
      borderTopStyle: reset.contains(fieldBorderTopStyle)
          ? null
          : merged.borderTopStyle,
      borderTopColor: reset.contains(fieldBorderTopColor)
          ? null
          : merged.borderTopColor,
      borderRightStyle: reset.contains(fieldBorderRightStyle)
          ? null
          : merged.borderRightStyle,
      borderRightColor: reset.contains(fieldBorderRightColor)
          ? null
          : merged.borderRightColor,
      borderBottomStyle: reset.contains(fieldBorderBottomStyle)
          ? null
          : merged.borderBottomStyle,
      borderBottomColor: reset.contains(fieldBorderBottomColor)
          ? null
          : merged.borderBottomColor,
      borderLeftStyle: reset.contains(fieldBorderLeftStyle)
          ? null
          : merged.borderLeftStyle,
      borderLeftColor: reset.contains(fieldBorderLeftColor)
          ? null
          : merged.borderLeftColor,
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
        other.numberFormat == numberFormat &&
        other.borderTopStyle == borderTopStyle &&
        other.borderTopColor == borderTopColor &&
        other.borderRightStyle == borderRightStyle &&
        other.borderRightColor == borderRightColor &&
        other.borderBottomStyle == borderBottomStyle &&
        other.borderBottomColor == borderBottomColor &&
        other.borderLeftStyle == borderLeftStyle &&
        other.borderLeftColor == borderLeftColor;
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
    borderTopStyle,
    borderTopColor,
    borderRightStyle,
    borderRightColor,
    borderBottomStyle,
    borderBottomColor,
    borderLeftStyle,
    borderLeftColor,
  );

  @override
  String toString() => 'TextStyleSpec(${toJson()})';
}

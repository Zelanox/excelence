/// Formats a cell's display value without changing the value stored in the
/// cell or used by formulas.
String formatCellValue(String value, String? numberFormat) {
  if (value.isEmpty ||
      numberFormat == null ||
      numberFormat == 'general' ||
      numberFormat == 'text') {
    return value;
  }

  final number = double.tryParse(value);

  if (number == null || !number.isFinite) {
    return value;
  }

  switch (numberFormat) {
    case 'number':
    case 'currency':
      return _groupedFixed(number);
    case 'percent':
      final percentage = number * 100;
      return percentage.isFinite ? '${_groupedFixed(percentage)}%' : value;
    case 'date':
      return _excelDate(number) ?? value;
    default:
      return value;
  }
}

String _groupedFixed(double value) {
  if (value.abs() >= 1e21) {
    return value.toString();
  }

  final fixed = value.abs().toStringAsFixed(2).split('.');
  final whole = fixed[0];
  final grouped = StringBuffer();

  for (var index = 0; index < whole.length; index++) {
    if (index > 0 && (whole.length - index) % 3 == 0) {
      grouped.write(',');
    }

    grouped.write(whole[index]);
  }

  return '${value.isNegative ? '-' : ''}$grouped.${fixed[1]}';
}

String? _excelDate(double serial) {
  if (serial < 0 || serial > 2958465) {
    return null;
  }

  var days = serial.floor();

  if (days > 0 && days < 60) {
    days++;
  }

  final date = DateTime(1899, 12, 30).add(Duration(days: days));
  final year = date.year.toString().padLeft(4, '0');
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');

  return '$year-$month-$day';
}

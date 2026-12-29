/// Plain CSV read/write for Haley's document workspace (RFC 4180 subset).
/// Cells are data only; nothing here evaluates formulas or follows links.
abstract final class HaleyTableText {
  static const maxRows = 5000;
  static const maxCols = 64;

  /// Parses CSV text. Returns null when it is not a usable table.
  static List<List<String>>? parse(String text) {
    final rows = <List<String>>[];
    var row = <String>[];
    final cell = StringBuffer();
    var quoted = false;
    var i = 0;
    final t = text.startsWith('﻿') ? text.substring(1) : text;
    void endCell() {
      row.add(cell.toString());
      cell.clear();
    }

    bool endRow() {
      endCell();
      if (row.length > maxCols) return false;
      if (!(row.length == 1 && row.first.isEmpty)) rows.add(row);
      row = <String>[];
      return rows.length <= maxRows;
    }

    while (i < t.length) {
      final c = t[i];
      if (quoted) {
        if (c == '"') {
          if (i + 1 < t.length && t[i + 1] == '"') {
            cell.write('"');
            i++;
          } else {
            quoted = false;
          }
        } else {
          cell.write(c);
        }
      } else if (c == '"' && cell.isEmpty) {
        quoted = true;
      } else if (c == ',') {
        endCell();
      } else if (c == '\n' || c == '\r') {
        if (c == '\r' && i + 1 < t.length && t[i + 1] == '\n') i++;
        if (!endRow()) return null;
      } else {
        cell.write(c);
      }
      i++;
    }
    if (quoted) return null;
    if (cell.isNotEmpty || row.isNotEmpty) {
      if (!endRow()) return null;
    }
    return rows.isEmpty ? null : rows;
  }

  /// A cell that a spreadsheet would run as a formula is prefixed with an
  /// apostrophe so a saved copy stays plain data. Negative numbers stay numeric.
  static String writeCell(String text) {
    final trimmed = text.trimLeft();
    final formula = (trimmed.isNotEmpty && '=+-@'.contains(trimmed[0])) ||
        RegExp(r'^[\t\r\n]').hasMatch(text);
    final literal = formula && double.tryParse(text.replaceAll(',', '')) == null
        ? "'$text" : text;
    return RegExp(r'[",\r\n]').hasMatch(literal)
        ? '"${literal.replaceAll('"', '""')}"' : literal;
  }

  /// Writes rows as CSV, preserving an exact cell boundary for every value.
  static String write(List<List<String>> rows) =>
      '${rows.map((r) => r.map(writeCell).join(',')).join('\r\n')}\r\n';
}

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:monekin/core/database/utils/minor_units.dart';

typedef TableRows = List<List<Object?>>;
typedef RubleCell = ({int minor});
typedef DecimalCell = ({int unscaled, int digits});

/// Write typed SpreadsheetML without embedding formulas or external links.
/// Strings beginning with '=' remain inert inline strings, even in Excel.
abstract final class WorkbookWriter {
  static const _main =
      'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
  static const _doc =
      'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
  static const _rels =
      'http://schemas.openxmlformats.org/package/2006/relationships';
  static const _mime =
      'application/vnd.openxmlformats-officedocument.spreadsheetml';
  static const _declaration =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
  static String _escape(String value) => const HtmlEscape().convert(
    value
        .replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\uFFFE\uFFFF]'), '')
        .replaceAllMapped(
          RegExp(r'_x[0-9A-Fa-f]{4}_'),
          (m) => '_x005F_${m[0]!.substring(1)}',
        ),
  );
  static String _column(int n) {
    String name = '';
    while (n > 0) {
      n--;
      name = String.fromCharCode(65 + n % 26) + name;
      n ~/= 26;
    }
    return name;
  }

  static String _date(DateTime d) {
    final local = d.toLocal();
    final whole = DateTime.utc(local.year, local.month, local.day);
    final epoch = DateTime.utc(
      1899,
      12,
      whole.isBefore(DateTime.utc(1900, 3)) ? 31 : 30,
    );
    final time = Duration(
      hours: local.hour,
      minutes: local.minute,
      seconds: local.second,
    );
    return (whole.difference(epoch).inDays + time.inSeconds / 86400)
        .toStringAsFixed(10);
  }

  static String _sheet(TableRows data) {
    if (data.isEmpty ||
        data.first.isEmpty ||
        data.first.length > 100 ||
        data.length > 1048576) {
      throw const FormatException('sheet');
    }
    final n = data.first.length;
    final bottom = '${_column(n)}${data.length}';
    final out = StringBuffer(
      '''<worksheet xmlns="$_main"><dimension ref="A1:$bottom"/>
      <sheetViews><sheetView workbookViewId="0" showGridLines="0">
      <pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/>
      </sheetView></sheetViews><sheetFormatPr defaultRowHeight="19"/><cols>''',
    );
    for (int col = 0; col < n; col++) {
      int width = 15;
      for (final row in data.take(200)) {
        final entry = row.elementAtOrNull(col);
        final length = entry is String
            ? entry.length + 4
            : entry is DateTime
            ? 23
            : entry is RubleCell
            ? 18
            : 0;
        if (length > width) width = length.clamp(15, 48);
      }
      out.write(
        '<col min="${col + 1}" max="${col + 1}" width="$width" customWidth="1"/>',
      );
    }
    out.write('</cols><sheetData>');
    for (final (i, row) in data.indexed) {
      if (row.length > n) throw const FormatException('columns');
      final height = i == 0 ? ' ht="27" customHeight="1"' : '';
      out.write('<row r="${i + 1}"$height>');
      for (final (j, cell) in row.indexed) {
        if (cell == null) continue;
        final name = '${_column(j + 1)}${i + 1}';
        final number = switch (cell) {
          RubleCell() => (MinorUnits.decimal(cell.minor), 2),
          DecimalCell() => (
            MinorUnits.decimal(cell.unscaled, digits: cell.digits),
            4,
          ),
          DateTime() => (_date(cell), 3),
          int() => (cell.toString(), 4),
          _ => null,
        };
        if (number != null) {
          out.write('<c r="$name" s="${number.$2}"><v>${number.$1}</v></c>');
        } else {
          final value = cell.toString();
          if (value.length > 32767) throw const FormatException('cell');
          out.write(
            '<c r="$name" s="${i == 0 ? 1 : 0}" t="inlineStr"><is><t xml:space="preserve">${_escape(value)}</t></is></c>',
          );
        }
      }
      out.write('</row>');
    }
    out.write('</sheetData><autoFilter ref="A1:$bottom"/></worksheet>');
    return out.toString();
  }

  static Uint8List create(Map<String, TableRows> sheets) {
    if (sheets.isEmpty || sheets.length > 20) {
      throw const FormatException('count');
    }
    final archive = Archive();
    void put(String path, String content) =>
        archive.add(ArchiveFile.string(path, '$_declaration$content'));
    final manifest = StringBuffer(
      '''<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
    <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
    <Default Extension="xml" ContentType="application/xml"/>
    <Override PartName="/xl/workbook.xml" ContentType="$_mime.sheet.main+xml"/>
    <Override PartName="/xl/styles.xml" ContentType="$_mime.styles+xml"/>''',
    );
    final book = StringBuffer(
      '<workbook xmlns="$_main" xmlns:r="$_doc"><bookViews><workbookView/></bookViews><sheets>',
    );
    final relations = StringBuffer(
      '<Relationships xmlns="$_rels"><Relationship Id="rId0" Type="$_doc/styles" Target="styles.xml"/>',
    );
    for (final (i, entry) in sheets.entries.indexed) {
      final id = i + 1, name = entry.key;
      if (name.isEmpty ||
          name.length > 31 ||
          RegExp(r'[\\/*?:\[\]]').hasMatch(name)) {
        throw const FormatException('sheet_name');
      }
      final file = 'worksheets/sheet$id.xml';
      manifest.write(
        '<Override PartName="/xl/$file" ContentType="$_mime.worksheet+xml"/>',
      );
      book.write(
        '<sheet name="${_escape(name)}" sheetId="$id" r:id="rId$id"/>',
      );
      relations.write(
        '<Relationship Id="rId$id" Type="$_doc/worksheet" Target="$file"/>',
      );
      put('xl/$file', _sheet(entry.value));
    }
    put('[Content_Types].xml', '$manifest</Types>');
    put(
      '_rels/.rels',
      '<Relationships xmlns="$_rels"><Relationship Id="rId1" Type="$_doc/officeDocument" Target="xl/workbook.xml"/></Relationships>',
    );
    put('xl/workbook.xml', '$book</sheets></workbook>');
    put('xl/_rels/workbook.xml.rels', '$relations</Relationships>');
    put(
      'xl/styles.xml',
      '''<styleSheet xmlns="$_main">
      <numFmts count="2">
        <numFmt numFmtId="164" formatCode="#,##0.00 &quot;₽&quot;;[Red]-#,##0.00 &quot;₽&quot;"/>
        <numFmt numFmtId="165" formatCode="dd.mm.yyyy hh:mm:ss"/>
      </numFmts>
      <fonts count="2"><font><sz val="11"/><color rgb="FF142444"/><name val="Calibri"/></font>
        <font><b/><sz val="11"/><color rgb="FF66E3CC"/><name val="Calibri"/></font></fonts>
      <fills count="3"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill>
        <fill><patternFill patternType="solid"><fgColor rgb="FF142444"/><bgColor indexed="64"/></patternFill></fill></fills>
      <borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>
      <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
      <cellXfs count="5">
        <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
        <xf numFmtId="0" fontId="1" fillId="2" borderId="0" xfId="0" applyFont="1" applyFill="1" applyAlignment="1"><alignment horizontal="left" vertical="center" indent="1"/></xf>
        <xf numFmtId="164" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>
        <xf numFmtId="165" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>
        <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
      </cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>''',
    );
    return ZipEncoder().encodeBytes(archive);
  }
}

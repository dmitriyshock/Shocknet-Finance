import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;
import 'package:xml/xml.dart';

/// Bounded, read-only subset of the OOXML package format. Do not mount or
/// extract the archive. Reject encrypted workbooks, Zip64, macros and links.
class _Inflated implements Sink<List<int>> {
  _Inflated(this.limit);
  final int limit;
  final bytes = BytesBuilder(copy: true);
  @override
  void add(List<int> part) {
    if (bytes.length + part.length > limit) {
      throw const FormatException('zip_size');
    }
    bytes.add(part);
  }

  @override
  void close() {}
}

typedef _Part = ({int at, int method, int compressed, int size, int crc});

class _Book {
  _Book(this.bytes) : data = ByteData.sublistView(bytes) {
    if (bytes.length < 22 || bytes.length > 16 * 1024 * 1024) {
      throw const FormatException('zip');
    }
    int end = bytes.length - 22;
    while (end >= 0 && bytes.length - end <= 65557 && u32(end) != 0x06054b50) {
      end--;
    }
    if (end < 0 ||
        bytes.length - end > 65557 ||
        u16(end + 20) + end + 22 != bytes.length ||
        u16(end + 4) != 0 ||
        u16(end + 6) != 0 ||
        u16(end + 8) != u16(end + 10)) {
      throw const FormatException('directory');
    }
    final count = u16(end + 10), offset = u32(end + 16);
    if (count == 0 || count > 400 || offset + u32(end + 12) != end) {
      throw const FormatException('size');
    }
    int cursor = offset, total = 0;
    for (int i = 0; i < count; i++) {
      if (cursor + 46 > end || u32(cursor) != 0x02014b50) {
        throw const FormatException('entry');
      }
      final flags = u16(cursor + 8),
          method = u16(cursor + 10),
          crc = u32(cursor + 16);
      final compressed = u32(cursor + 20),
          size = u32(cursor + 24),
          nameLen = u16(cursor + 28);
      final at = u32(cursor + 42);
      total += size;
      if (nameLen < 1 ||
          nameLen > 256 ||
          cursor + 46 + nameLen > end ||
          at + 30 > offset ||
          u32(at) != 0x04034b50 ||
          u16(at + 8) != method ||
          u16(at + 6) != flags ||
          (flags & 0x41) != 0 ||
          ![0, 8].contains(method) ||
          size > 12 * 1024 * 1024 ||
          total > 30 * 1024 * 1024 ||
          u16(at + 26) != nameLen ||
          u16(cursor + 34) != 0 ||
          ((u32(cursor + 38) >> 16) & 0xf000) == 0xa000) {
        throw const FormatException('zip_entry');
      }
      final name = decode(cursor + 46, nameLen);
      if (name != decode(at + 30, nameLen) ||
          name.startsWith('/') ||
          name.contains('..') ||
          name.contains('\\') ||
          name.contains('\x00') ||
          parts.containsKey(name) ||
          RegExp(
            r'(^|/)(externalLinks|embeddings|activeX|macrosheets)/|vbaProject|\.bin$',
            caseSensitive: false,
          ).hasMatch(name)) {
        throw const FormatException('zip_path');
      }
      final start = at + 30 + nameLen + u16(at + 28);
      if (start + compressed > offset) {
        throw const FormatException('zip_offset');
      }
      parts[name] = (
        at: start,
        method: method,
        compressed: compressed,
        size: size,
        crc: crc,
      );
      cursor += 46 + nameLen + u16(cursor + 30) + u16(cursor + 32);
    }
    if (cursor != end || !parts.containsKey('[Content_Types].xml')) {
      throw const FormatException('xlsx');
    }
  }
  final Uint8List bytes;
  final ByteData data;
  final parts = <String, _Part>{};
  int u16(int at) => data.getUint16(at, Endian.little);
  int u32(int at) => data.getUint32(at, Endian.little);
  String decode(int at, int length) =>
      utf8.decode(Uint8List.sublistView(bytes, at, at + length));
  XmlDocument xml(String path) {
    final p = parts[path];
    if (p == null || p.size == 0) throw const FormatException('part');
    final block = Uint8List.sublistView(bytes, p.at, p.at + p.compressed);
    Uint8List result;
    if (p.method == 0) {
      result = block;
    } else {
      final sink = _Inflated(p.size);
      final inflate = ZLibDecoder(raw: true).startChunkedConversion(sink);
      for (int i = 0; i < block.length; i += 2048) {
        final end = i + 2048 > block.length ? block.length : i + 2048;
        inflate.add(Uint8List.sublistView(block, i, end));
      }
      inflate.close();
      result = sink.bytes.takeBytes();
    }
    if (result.length != p.size || getCrc32(result) != p.crc) {
      throw const FormatException('crc');
    }
    final text = utf8.decode(result);
    if (RegExp(
          r'<!DOCTYPE|<!ENTITY|TargetMode\s*=\s*["'
          "'"
          r']External',
          caseSensitive: false,
        ).hasMatch(text) ||
        '<'.allMatches(text).length > 600000) {
      throw const FormatException('xml');
    }
    return XmlDocument.parse(text);
  }
}

typedef BookSheet = ({String title, List<List<String>> rows, bool epoch1904});

class WorkbookReader {
  static List<BookSheet> read(Uint8List bytes) {
    try {
      return _extract(_Book(bytes));
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('workbook');
    }
  }

  static int _column(String? ref, int fallback) {
    if (ref == null) return fallback;
    final letters = RegExp('^[A-Z]{1,3}').firstMatch(ref)?[0];
    if (letters == null) throw const FormatException('cell');
    var n = 0;
    for (final char in letters.codeUnits) {
      n = n * 26 + char - 64;
    }
    return n - 1;
  }

  static String _text(XmlElement node) =>
      node.findAllElements('t').map((e) => e.innerText).join();

  static List<BookSheet> _extract(_Book book) {
    final manifest = book.xml('xl/workbook.xml');
    final epoch1904 = ['true', '1'].contains(
      manifest
          .findAllElements('workbookPr')
          .firstOrNull
          ?.getAttribute('date1904'),
    );
    final rels = book.xml('xl/_rels/workbook.xml.rels');
    final paths = <String, String>{};
    for (final node in rels.findAllElements('Relationship')) {
      final id = node.getAttribute('Id'), target = node.getAttribute('Target');
      if (id == null ||
          target == null ||
          node.getAttribute('TargetMode') == 'External') {
        throw const FormatException('relationship');
      }
      if (node.getAttribute('Type')?.endsWith('/worksheet') != true) continue;
      final path = target.startsWith('/') ? target.substring(1) : 'xl/$target';
      if (!RegExp(r'^xl/worksheets/[^/\\]+\.xml$').hasMatch(path)) {
        throw const FormatException('worksheet');
      }
      paths[id] = path;
    }
    final shared = <String>[];
    if (book.parts.containsKey('xl/sharedStrings.xml')) {
      final sst = book.xml('xl/sharedStrings.xml');
      for (final si in sst.findAllElements('si')) {
        final t = _text(si);
        if (t.length > 4096 || shared.length >= 80000) {
          throw const FormatException('shared');
        }
        shared.add(t);
      }
    }
    final result = <BookSheet>[];
    int cells = 0, allRows = 0, textSize = 0;
    for (final sheet in manifest.findAllElements('sheet')) {
      if (['hidden', 'veryHidden'].contains(sheet.getAttribute('state'))) {
        continue;
      }
      final path =
          paths[sheet.attributes
              .where((a) => a.name.local == 'id')
              .firstOrNull
              ?.value];
      if (path == null || result.length >= 20) {
        throw const FormatException('sheet');
      }
      final doc = book.xml(path);
      final rows = <List<String>>[];
      for (final row in doc.findAllElements('row')) {
        if (++allRows > 30000) throw const FormatException('rows');
        final values = <String>[];
        for (final cell in row.findElements('c')) {
          if (++cells > 220000) throw const FormatException('cells');
          final i = _column(cell.getAttribute('r'), values.length);
          if (i >= 100 || i < values.length) {
            throw const FormatException('column');
          }
          if (cell.getElement('f') != null) {
            throw const FormatException('formula');
          }
          final value = cell.getElement('v')?.innerText ?? '';
          final s = switch (cell.getAttribute('t')) {
            's' => shared[int.parse(value)],
            'inlineStr' => _text(cell),
            'e' => throw const FormatException('cell'),
            _ => value,
          };
          textSize += s.length;
          if (s.length > 4096 || textSize > 8000000) {
            throw const FormatException('text');
          }
          while (values.length < i) {
            values.add('');
          }
          values.add(s);
        }
        if (values.any((s) => s.trim().isNotEmpty)) rows.add(values);
      }
      if (rows.isNotEmpty) {
        result.add((
          title: sheet.getAttribute('name') ?? '${result.length + 1}',
          rows: rows,
          epoch1904: epoch1904,
        ));
      }
    }
    if (result.isEmpty) throw const FormatException('empty_workbook');
    return result;
  }

  static DateTime date(String value, {bool epoch1904 = false}) {
    final serial = double.tryParse(value);
    if (serial == null ||
        !serial.isFinite ||
        serial < 0 ||
        serial > 74000 ||
        (!epoch1904 && serial.floor() == 60)) {
      throw const FormatException('excel_date');
    }
    final base = epoch1904
        ? DateTime.utc(1904)
        : DateTime.utc(1899, 12, serial < 60 ? 31 : 30);
    final d = base.add(Duration(seconds: (serial * 86400).round()));
    if (d.year < 1900 || d.year > 2100) throw const FormatException('date');
    return DateTime(d.year, d.month, d.day, d.hour, d.minute, d.second);
  }
}

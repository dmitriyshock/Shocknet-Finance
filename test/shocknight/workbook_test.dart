import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/services/shocknight/xlsx_reader.dart';
import 'package:monekin/core/services/shocknight/xlsx_writer.dart';

void main() {
  final date = DateTime(2026, 1, 7, 9, 38, 34);
  Uint8List create() => WorkbookWriter.create({
    'Операции': [
      ['Дата', 'Сумма', 'Описание', 'Количество'],
      [
        date,
        (minor: -123456),
        '=СУММ(1+1) & <чек>',
        (unscaled: 1500, digits: 3),
      ],
      [date, (minor: 1), 'Чай', '0123'],
    ],
    'Счета': [
      ['Название', 'Остаток'],
      ['Наличные', (minor: 12345)],
    ],
  });
  test('read a separate openpyxl fixture with dates and typed money', () {
    final book = WorkbookReader.read(
      File('test/shocknight/synthetic.xlsx').readAsBytesSync(),
    );
    expect(book.single.title, 'Выписка');
    final rows = book.single.rows;
    expect(rows.length, 4);
    expect(WorkbookReader.date(rows[1][0]), DateTime(2025, 12, 8, 7, 30));
    expect(rows[1][1], '-100.51');
    expect(rows[1][4], 'Лента');
  });
  test(
    'write multiple sheets, typed numbers, safe strings and date fractions',
    () {
      final buffer = create();
      const path = String.fromEnvironment('BOOK_OUT');
      if (path.isNotEmpty) File(path).writeAsBytesSync(buffer);
      final book = WorkbookReader.read(buffer);
      expect(book.map((s) => s.title), ['Операции', 'Счета']);
      final rows = book.first.rows;
      expect(rows.first, ['Дата', 'Сумма', 'Описание', 'Количество']);
      expect(WorkbookReader.date(rows[1][0]), date);
      expect(rows[1].skip(1), ['-1234.56', '=СУММ(1+1) & <чек>', '1.500']);
      expect(rows[2].last, '0123');
      expect(book.last.rows.last.last, '123.45');
    },
  );
  test('reject zip traversal, macros, formula, corrupt file, entities and decompression bounds', () {
    final data = create();
    for (final extra in [
      '../forbidden',
      'xl/vbaProject.bin',
      'xl/externalLinks/link.xml',
      'xl/embeddings/file.dat',
    ]) {
      final archive = ZipDecoder().decodeBytes(data)
        ..add(ArchiveFile.string(extra, 'test'));
      expect(
        () => WorkbookReader.read(ZipEncoder().encodeBytes(archive)),
        throwsFormatException,
      );
    }
    for (final extra in [
      '<!DOCTYPE foo [<!ENTITY x "test">]><worksheet/>',
      '<worksheet><row><c r="A1"><f>HYPERLINK("https://example.com")</f><v>5</v></c></row></worksheet>',
      '<worksheet><row><c r="ZZZ1"><v>5</v></c></row></worksheet>',
    ]) {
      final a = ZipDecoder().decodeBytes(data)
        ..add(ArchiveFile.string('xl/worksheets/sheet1.xml', extra));
      expect(
        () => WorkbookReader.read(ZipEncoder().encodeBytes(a)),
        throwsFormatException,
      );
    }
    final altered = Uint8List.fromList(data);
    final central = latin1.decode(altered).indexOf('PK\x01\x02');
    ByteData.sublistView(altered).setUint32(central + 24, 10, Endian.little);
    expect(() => WorkbookReader.read(altered), throwsFormatException);
    expect(
      () =>
          WorkbookReader.read(Uint8List.sublistView(data, 0, data.length - 4)),
      throwsFormatException,
    );
    expect(() => WorkbookReader.date('60'), throwsFormatException);
  });
}

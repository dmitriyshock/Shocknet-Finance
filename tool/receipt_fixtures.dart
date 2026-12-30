// Generate only synthetic, inert files. No third-party data or URLs.
import 'dart:io';
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

Future<void> main(List<String> args) async {
  final dir = Directory(args.single)..createSync(recursive: true);
  final font = pw.Font.ttf(
    ByteData.sublistView(
      await File('assets/fonts/Nunito/Nunito-Medium.ttf').readAsBytes(),
    ),
  );
  Future<void> save(String file, pw.Widget body) async {
    final doc = pw.Document();
    doc.addPage(
      pw.Page(
        pageFormat: const PdfPageFormat(400, 400, marginAll: 30),
        build: (_) => body,
      ),
    );
    await File('${dir.path}/$file.pdf').writeAsBytes(await doc.save());
  }

  pw.Widget ticket(List<String> rows) => pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: [
      for (final row in rows)
        pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 6),
          child: pw.Text(row, style: pw.TextStyle(font: font, fontSize: 20)),
        ),
    ],
  );
  await save(
    'ticket',
    ticket([
      'Кассовый чек',
      'Лента',
      '21.11.2025 09:14:38',
      'Молоко 1 шт x 101,10 = 101,10',
      'Хлеб 2 шт x 50,57 = 101,14',
      'Итого 202,24',
      'Банковской картой 202,24',
    ]),
  );
  await save(
    'paper',
    ticket([
      'Кассовый чек',
      'Пятёрочка',
      '12.02.2026 10:30',
      'Яблоки 147,60',
      'Сок 200,50',
      'Итого 348,10',
    ]),
  );
  // Generated PDF for exercising the Android text extraction path. All
  // names and values are test inputs, with no imported statement or logo.
  final statement = pw.Document();
  statement.addPage(
    pw.Page(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(28),
      build: (_) => ticket([
        'Тест импорта Т-Банк',
        'Синтетические данные для проверки. Образец не выпущен банком.',
        'Дата и время операции    Дата списания',
        'Сумма операции    Сумма платежа    Описание    Номер карты',
        '02.03.2026 10:17   03.03.2026 09:00',
        '−1 234,56 ₽   -1234.56 RUB    Лента    *7777',
        '05.03.2026 19:04   06.03.2026 00:41',
        '+1 200,01 ₽   +1 200,01 RUR    Возврат покупки    *4242',
        '07.03.2026 12:31   07.03.2026 17:05',
        '−20,00 EUR   −1 702,90 ₽    Конвертация    *7777',
        'Итого поступлений за период +1 200,01 ₽',
      ]),
    ),
  );
  await File('${dir.path}/statement.pdf').writeAsBytes(await statement.save());

  pw.Widget qr(double size) => pw.BarcodeWidget(
    data: 't=20251221T0914&s=705.30&fn=0000000000000001&i=12&fp=0001&n=1',
    barcode: pw.Barcode.qrCode(),
    width: size,
    height: size,
    drawText: false,
  );
  await save('matrix', pw.Center(child: qr(290)));
  // AVD imagefile maps the square fixture to a cropped portrait sensor.
  // Leave enough margin for all three finder patterns and a quiet zone.
  await save(
    'camera-qr',
    pw.Align(alignment: pw.Alignment.centerLeft, child: qr(142)),
  );
}

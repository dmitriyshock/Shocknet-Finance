import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/services/shocknight/documents.dart';

const _matrix = 't=20251221T0914&s=705.30&fn=0000000000000001&i=12&fp=0001&n=1';
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const api = DeviceDocuments();
  const documents = MethodChannel('com.shocknight.finance/documents');
  const paper = MethodChannel('com.shocknight.finance/paper');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() {
    messenger.setMockMethodCallHandler(documents, null);
    messenger.setMockMethodCallHandler(paper, null);
  });
  test('Identifies bytes rather than trusting MIME data from senders', () {
    DocumentInput doc(List<int> b) =>
        DocumentInput(Uint8List.fromList(b), type: 'text/plain');
    expect(doc([0, 5, 0]).kind, DocumentKind.unknown);
    expect(doc('ID3'.codeUnits).audioExtension, 'mp3');
    expect(doc([0, 0, 0, 0, ...'ftypM4A '.codeUnits]).audioExtension, 'm4a');
    expect(doc([0, 0, 0, 0, ...'ftypheic'.codeUnits]).kind, DocumentKind.image);
    expect(doc('%PDF-1.6'.codeUnits).kind, DocumentKind.pdf);
    expect(doc([80, 75, 3, 4]).kind, DocumentKind.spreadsheet);
    expect(doc([137, 80, 78, 71, 13, 10, 26, 10]).kind, DocumentKind.image);
    expect(
      () => DocumentInput.platform({'type': 'image/png', 'bytes': null}),
      throwsFormatException,
    );
  });
  test('Reads Russian UTF-8, Windows-1251 and UTF-16LE', () {
    expect(DocumentInput.text('Магазин').decode(), 'Магазин');
    expect(
      DocumentInput(
        Uint8List.fromList([
          0xcc,
          0xe0,
          0xe3,
          0xe0,
          0xe7,
          0xe8,
          0xed,
          0x20,
          0xa8,
        ]),
      ).decode(),
      'Магазин Ё',
    );
    expect(
      DocumentInput(Uint8List.fromList([255, 254, 0x1c, 4, 0x30, 4])).decode(),
      'Ма',
    );
  });
  test(
    'Bridges a system share to the safe receipt parser with a content hash',
    () async {
      messenger.setMockMethodCallHandler(documents, (call) async {
        expect(call.method, 'incoming');
        return {
          'type': 'application/pdf',
          'bytes': Uint8List.fromList('%PDF-1.7'.codeUnits),
        };
      });
      messenger.setMockMethodCallHandler(paper, (call) async {
        expect(call.method, 'pdf');
        return {
          'text': 'Лента\nКассовый чек\n12.04.2026 10:00\nИТОГО: 50,50',
          'ocr': true,
        };
      });
      final d = (await api.receipts((await api.incoming())!)).single;
      expect(d.needsReview, isTrue);
      expect(d.totalMinor, 5050);
      expect(d.fileHash, hasLength(64));
    },
  );
  test(
    'Received URL does not trigger a network request or become a QR receipt',
    () async {
      messenger.setMockMethodCallHandler(
        paper,
        (call) async => {
          'text': '',
          'qr': 'https://example.test/',
          'ocr': false,
        },
      );
      final file = DocumentInput(Uint8List.fromList([255, 216, 255]));
      await expectLater(
        api.receipts(file, qrOnly: true),
        throwsFormatException,
      );
    },
  );

  final photo = DocumentInput(
    Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]),
  );
  for (final (label, text) in [
    ('square brackets', '[=] ‘Arm: [=]\neet СЕ\nfe) a be'),
    ('curly brackets', '{[1]'),
    ('empty OCR', ''),
    (
      'a JSON document printed in the image',
      '{"totalSum":100,"dateTime":"2025-12-21","operationType":1,"retailPlace":"Магнит"}',
    ),
    ('truncated HTML', '<div><input name="banner">'),
    ('matching human-readable QR', _matrix),
  ]) {
    test(
      'The scanned QR survives $label without inventing items or the seller',
      () async {
        messenger.setMockMethodCallHandler(
          paper,
          (call) async => {'text': text, 'qr': _matrix, 'ocr': true},
        );
        final receipt = (await api.receipts(photo)).single;
        expect(receipt.totalMinor, 70530);
        expect(receipt.date, DateTime(2025, 12, 21, 9, 14));
        expect(receipt.fn, '0000000000000001');
        expect(receipt.fp, '0001');
        expect(receipt.items, isEmpty);
        expect(receipt.merchant, 'Кассовый чек');
        expect(receipt.needsReview, isTrue);
        expect(receipt.fileHash, hasLength(64));
      },
    );
  }
  test('An unrelated QR cannot replace written facts or launch an external request', () async {
    messenger.setMockMethodCallHandler(
      paper,
      (call) async => {
        'text': '[=]\nКассовый чек\nЛента\n21.12.2025 09:14\nМолоко 100,00\nИтого: 100,00',
        'qr': _matrix,
        'ocr': true,
      },
    );
    final d = (await api.receipts(photo)).single;
    expect(d.totalMinor, 10000);
    expect(d.merchant, 'Лента');
    expect(d.fn, isNull);
    expect(d.needsReview, isTrue);
    final only = (await api.receipts(photo, qrOnly: true)).single;
    expect(only.totalMinor, 70530);
    expect(only.items, isEmpty);
  });
  test('Matching paper and QR preserve the exact basket, but still require OCR review', () async {
    messenger.setMockMethodCallHandler(
      paper,
      (call) async => {
        'text': '[=]\nКассовый чек\nЛента\n21.12.2025 09:14\nМолоко 705,30\nИтого: 705,30',
        'qr': _matrix,
        'ocr': true,
      },
    );
    final d = (await api.receipts(photo)).single;
    expect(d.totalMinor, 70530);
    expect(d.merchant, 'Лента');
    expect(d.items.single.totalMinor, 70530);
    expect(d.fp, '0001');
    expect(d.needsReview, isTrue);
  });
  test('A different printed fiscal code and a scanned code cannot be silently merged', () async {
    messenger.setMockMethodCallHandler(
      paper,
      (call) async => {
        'text': _matrix.replaceFirst('705.30', '50.00'),
        'qr': _matrix,
        'ocr': true,
      },
    );
    await expectLater(api.receipts(photo), throwsFormatException);
  });
}

import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/services/shocknight/documents.dart';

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
}

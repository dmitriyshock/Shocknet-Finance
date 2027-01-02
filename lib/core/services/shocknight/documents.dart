import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:monekin/core/models/imports/draft.dart';

import 'receipt_parser.dart';

typedef DocumentText = ({String text, String? qr, bool ocr});

enum DocumentKind { text, pdf, image, spreadsheet, audio, unknown }

class DocumentInput {
  const DocumentInput(this.bytes, {this.type = 'application/octet-stream'});
  final Uint8List bytes;
  final String type;

  factory DocumentInput.text(String content) =>
      DocumentInput(utf8.encode(content), type: 'text/plain');

  factory DocumentInput.platform(Map data) {
    final b = data['bytes'];
    final t = data['type'];
    if (b is! Uint8List ||
        t is! String ||
        b.isEmpty ||
        b.length > 48 * 1024 * 1024) {
      throw const FormatException('document');
    }
    return DocumentInput(b, type: t.toLowerCase().split(';').first.trim());
  }

  bool _signature(List<int> data, {int offset = 0}) {
    if (bytes.length < offset + data.length) return false;
    for (int i = 0; i < data.length; i++) {
      if (bytes[offset + i] != data[i]) return false;
    }
    return true;
  }

  bool _ascii(String magic, [int offset = 0]) =>
      _signature(magic.codeUnits, offset: offset);
  String? get audioExtension {
    if (_ascii('RIFF') && _ascii('WAVE', 8)) return 'wav';
    if (_ascii('OggS')) return 'ogg';
    if (_ascii('fLaC')) return 'flac';
    if (_ascii('ftyp', 4) && !_isoImage) return 'm4a';
    if (_ascii('ID3') ||
        (bytes.length > 2 &&
            bytes[0] == 255 &&
            (bytes[1] & 0xe0) == 0xe0 &&
            (bytes[1] & 6) == 2 &&
            (bytes[1] & 24) != 8)) {
      return 'mp3';
    }
    if (_signature([0x1a, 0x45, 0xdf, 0xa3])) return 'webm';
    return null;
  }

  bool get _isoImage =>
      _ascii('ftyp', 4) &&
      ['heic', 'heix', 'hevc', 'avif', 'mif1'].any((tag) => _ascii(tag, 8));

  DocumentKind get kind {
    if (bytes.isEmpty || bytes.length > 16 * 1024 * 1024) {
      return DocumentKind.unknown;
    }
    if (_ascii('%PDF-')) return DocumentKind.pdf;
    if (_signature([80, 75, 3, 4])) return DocumentKind.spreadsheet;
    if (_signature([255, 216, 255]) ||
        _signature([137, 80, 78, 71, 13, 10, 26, 10]) ||
        (_ascii('RIFF') && _ascii('WEBP', 8)) ||
        _isoImage ||
        _ascii('GIF89a') ||
        _ascii('GIF87a') ||
        _ascii('BM')) {
      return DocumentKind.image;
    }
    if (audioExtension != null) return DocumentKind.audio;
    if (_signature([255, 254]) || _signature([254, 255])) {
      return DocumentKind.text;
    }
    if (bytes.take(1024).any((b) => b < 9 || (b > 13 && b < 32))) {
      return DocumentKind.unknown;
    }
    return DocumentKind.text;
  }

  String decode({bool markControls = false}) {
    if (kind != DocumentKind.text || bytes.length > 6000000) {
      throw const FormatException('document');
    }
    String text;
    if (_signature([255, 254]) || _signature([254, 255])) {
      if (bytes.length.isOdd) throw const FormatException('text');
      final view = ByteData.sublistView(bytes);
      final order = bytes.first == 255 ? Endian.little : Endian.big;
      text = String.fromCharCodes([
        for (int i = 2; i < bytes.length; i += 2) view.getUint16(i, order),
      ]);
    } else {
      try {
        text = utf8.decode(bytes);
      } on FormatException {
        // Windows-1251 is still used in some Russian statement exports.
        const offsets =
            '\u0402\u0403\u201a\u0453\u201e\u2026\u2020\u2021\u20ac\u2030\u0409\u2039\u040a\u040c\u040b\u040f'
            '\u0452\u2018\u2019\u201c\u201d\u2022\u2013\u2014\ufffd\u2122\u0459\u203a\u045a\u045c\u045b\u045f'
            '\xa0\u040e\u045e\u0408\xa4\u0490\xa6\xa7\u0401\xa9\u0404\xab\xac\xad\xae\u0407'
            '\xb0\xb1\u0406\u0456\u0491\xb5\xb6\xb7\u0451\u2116\u0454\xbb\u0458\u0405\u0455\u0457';
        text = String.fromCharCodes(
          bytes.map(
            (v) => v < 128
                ? v
                : v >= 192
                ? v + 848
                : offsets.codeUnitAt(v - 128),
          ),
        );
      }
    }
    if (text.length > ReceiptParser.maxText ||
        text.contains('\u0000') ||
        text.contains('\ufffd')) {
      throw const FormatException('text');
    }
    return markControls
        ? cleanText(text, markControls: true)
        : cleanDocument(text);
  }
}

/// Access is initiated from a visible action. A system share is only consumed
/// after the app lock has been dismissed. Never automatically open a URL.
class DeviceDocuments {
  const DeviceDocuments();
  static const _documents = MethodChannel('com.shocknight.finance/documents');
  static const _paper = MethodChannel('com.shocknight.finance/paper');

  void onShare(AsyncCallback? callback) {
    _documents.setMethodCallHandler(
      callback == null
          ? null
          : (call) async {
              if (call.method == 'incoming') await callback();
            },
    );
  }

  Future<DocumentInput?> _read(String action, [String? kind]) async {
    final result = await _documents.invokeMapMethod<String, dynamic>(
      action,
      kind,
    );
    if (result == null) return null;
    return DocumentInput.platform(result);
  }

  Future<DocumentInput?> incoming() => _read('incoming');
  Future<DocumentInput?> open([String? kind]) => _read('open', kind);
  Future<DocumentInput?> photo() => _read('photo');
  Future<void> startRecording() => _documents.invokeMethod<void>('record');
  Future<DocumentInput?> stopRecording() => _read('stop');
  Future<void> cancelRecording() => _documents.invokeMethod<void>('cancel');

  Future<bool> save(String fileName, String mime, Uint8List data) async =>
      await _documents.invokeMethod<bool>('save', {
        'bytes': data,
        'type': mime,
        'name': fileName,
      }) ??
      false;

  Future<DocumentText> extract(
    DocumentInput input, {
    bool qrOnly = false,
  }) async {
    final kind = input.kind;
    if (kind == DocumentKind.text) {
      return (text: input.decode(), qr: null, ocr: false);
    }
    if (kind != DocumentKind.pdf && kind != DocumentKind.image) {
      throw const FormatException('document');
    }
    final response = await _paper.invokeMapMethod<String, dynamic>(kind.name, {
      'bytes': input.bytes,
      'qrOnly': qrOnly,
    });
    if (response == null) throw const FormatException('document');
    final text = cleanDocument(response['text'] as String);
    final code = response['qr'] as String?;
    if ((qrOnly || text.isEmpty) && code == null) {
      throw const FormatException('qr');
    }
    return (text: text, qr: code, ocr: response['ocr'] == true);
  }

  Future<List<FinanceDraft>> receipts(
    DocumentInput file, {
    DraftSource source = DraftSource.file,
    DateTime? received,
    String? accountId,
    bool qrOnly = false,
    void Function(String)? onContent,
  }) async {
    final data = await extract(file, qrOnly: qrOnly);
    if (data.text.isNotEmpty) onContent?.call(data.text);
    if (data.qr != null) onContent?.call(data.qr!);
    // A real barcode is an independent observation. OCR on the pattern
    // itself often yields leading '[' or '{' and must not select JSON mode.
    final text = qrOnly ? '' : data.text;
    String? scannedQr;
    if (data.qr != null) {
      try {
        const ReceiptParser().parseQr(data.qr!);
        scannedQr = data.qr;
      } on FormatException {
        if (qrOnly || text.isEmpty) rethrow;
      }
    }
    final bytes = file.bytes;
    final ocr = data.ocr;
    return compute(_parse, (
      text: text,
      scannedQr: scannedQr,
      source: source,
      bytes: bytes,
      received: received,
      accountId: accountId,
      ocr: ocr,
    ));
  }

  static List<FinanceDraft> _parse(
    ({
      String text,
      String? scannedQr,
      DraftSource source,
      Uint8List bytes,
      DateTime? received,
      String? accountId,
      bool ocr,
    })
    input,
  ) => const ReceiptParser().parse(
    input.text,
    scannedQr: input.scannedQr,
    source: input.source,
    fileHash: digestBytes(input.bytes),
    received: input.received,
    accountId: input.accountId,
    ocr: input.ocr,
  );
}

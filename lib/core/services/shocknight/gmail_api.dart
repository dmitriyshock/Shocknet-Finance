import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:monekin/core/models/imports/draft.dart';

import 'documents.dart';
import 'google_access.dart';
import 'network.dart';
import 'ofd_link.dart';
import 'receipt_evidence.dart';
import 'receipt_parser.dart';

typedef MailJson = Map<String, dynamic>;

/// Limits the search to receipt-related mail. Each user-entered address is
/// parsed before it can enter Google's query language.
class MailFilter {
  MailFilter({this.since, this.until, List<String> senders = const []})
    : senders = normalize(senders) {
    if (since != null && until != null && !since!.isBefore(until!)) {
      throw const FormatException('range');
    }
  }
  final DateTime? since, until;
  final List<String> senders;
  static const known = [
    'ofd.ru',
    'platformaofd.ru',
    '1-ofd.ru',
    'taxcom.ru',
    'ofd.yandex.ru',
    'astral.ru',
    'e-ofd.ru',
    'sbis.ru',
    'kontur.ru',
    'cheq.ru',
    'ofd-ya.ru',
    'ao-ofd.ru',
    'cheki-online.ru',
  ];
  static final _sender = RegExp(
    r'^(?:[a-z0-9._%+-]{1,64}@)?(?:[a-z0-9][a-z0-9-]{0,62}\.)+[a-z]{2,30}$',
  );
  static List<String> normalize(Iterable<String> names) {
    final list =
        names
            .map((e) => e.trim().toLowerCase())
            .where((e) => e.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    if (list.length > 40 ||
        list.any((s) => s.length > 180 || !_sender.hasMatch(s)) ||
        list.join(' ').length > 1500) {
      throw const FormatException('sender');
    }
    return list;
  }

  String get query {
    final search = senders.isNotEmpty
        ? senders.map((s) => 'from:$s').join(' ')
        : 'subject:чек subject:чеки subject:receipt "кассовый чек" "электронный чек" ${known.toSet().map((s) => 'from:$s').join(' ')}';
    return [
      '{$search}',
      if (since != null) 'after:${since!.millisecondsSinceEpoch ~/ 1000 - 1}',
      if (until != null) 'before:${until!.millisecondsSinceEpoch ~/ 1000}',
      '-in:spam',
      '-in:trash',
      '-in:drafts',
      '-in:sent',
    ].join(' ');
  }

  static bool _matchesSender(String sender, String pattern) {
    final domain = sender.split('@').last;
    return pattern.contains('@')
        ? sender == pattern
        : domain == pattern || domain.endsWith('.$pattern');
  }

  /// DMARC verifies the sender's domain, not the relationship between that
  /// sender and the user. An arbitrary authenticated domain cannot debit an
  /// account by putting fiscal-looking fields in a receipt-themed message.
  bool mayPost(MailEnvelope m) {
    if (!m.authentic) return false;
    final sender = m.sender;
    final trusted = senders.isNotEmpty
        ? senders
        : const [
            ...known,
            'lenta.com',
            '5ka.ru',
            'magnit.ru',
            'perekrestok.ru',
            'ozon.ru',
            'market.yandex.ru',
          ];
    return trusted.any((pattern) => _matchesSender(sender, pattern));
  }

  bool accepts(MailEnvelope m, {bool searchHit = false}) {
    if (m.labels.any(const {'SENT', 'DRAFT', 'SPAM', 'TRASH'}.contains)) {
      return false;
    }
    if (since != null && m.received.isBefore(since!)) return false;
    if (until != null && !m.received.isBefore(until!)) return false;
    final sender = m.sender;
    bool matches(String pattern) => _matchesSender(sender, pattern);
    if (senders.isNotEmpty) return senders.any(matches);
    return known.any(matches) ||
        RegExp(
          r'(?:^|[^а-яa-zё])(?:чек(?:и|а|ов)?|receipt|e-receipt)(?:[^а-яa-zё]|$)',
          caseSensitive: false,
        ).hasMatch(m.subject) ||
        (searchHit && sender.contains('@'));
  }
}

class MailEnvelope {
  MailEnvelope(this.data) {
    final payload = data['payload'];
    final headers = payload is Map ? payload['headers'] : null;
    if (headers is List) {
      _uncertain = headers.length > 300;
      for (final h in headers.take(300)) {
        if (h is Map && h['name'] is String && h['value'] is String) {
          final name = (h['name'] as String).toLowerCase();
          final value = h['value'] as String;
          final identity = name == 'from' || name == 'authentication-results';
          if (_headers.containsKey(name) && identity) _uncertain = true;
          if (value.length > 8192) {
            if (identity) _uncertain = true;
            continue;
          }
          final unfolded = value.replaceAll(RegExp(r'\r?\n[ \t]+'), ' ').trim();
          final clean = cleanText(unfolded);
          // Display sanitization must never turn a malformed address into
          // an allowlisted one. Keep the receipt available for manual review.
          if (identity &&
              (clean != unfolded || RegExp(r'[\r\n\x7f]').hasMatch(clean))) {
            _uncertain = true;
          }
          _headers.putIfAbsent(name, () => clean);
        }
      }
    }
  }
  final Map<String, String> _headers = {};
  bool _uncertain = false;
  final MailJson data;
  List<String> get labels =>
      (data['labelIds'] as List? ?? const []).whereType<String>().toList();
  String get subject => _headers['subject'] ?? '';
  String get sender {
    final header = (_headers['from'] ?? '').toLowerCase().trim();
    final address =
        RegExp(r'<([^<>\s]+@[^<>\s]+)>\s*$').firstMatch(header)?[1] ?? header;
    return MailFilter._sender.hasMatch(address) && address.contains('@')
        ? address
        : '';
  }

  DateTime get received {
    final millis = int.tryParse(data['internalDate'].toString());
    if (millis == null || millis < 0 || millis > 4200000000000) {
      throw const FormatException('received');
    }
    return DateTime.fromMillisecondsSinceEpoch(millis);
  }

  // Comments and quoted strings in Authentication-Results are never
  // evidence. Only a separate, unambiguous method result counts.
  static String? _verifiedDomain(String auth) {
    final plain = StringBuffer();
    int depth = 0;
    bool quoted = false, escaped = false;
    for (final code in auth.codeUnits) {
      if (escaped) {
        escaped = false;
        continue;
      }
      if ((quoted || depth > 0) && code == 92) {
        escaped = true;
        continue;
      }
      if (depth == 0 && code == 34) {
        quoted = !quoted;
        plain.write(' ');
        continue;
      }
      if (quoted) continue;
      if (code == 40) {
        if (++depth > 8) return null;
        plain.write(' ');
      } else if (code == 41) {
        if (--depth < 0) return null;
      } else if (depth == 0) {
        plain.writeCharCode(code);
      }
    }
    if (escaped || quoted || depth != 0) return null;
    final sections = plain
        .toString()
        .toLowerCase()
        .split(';')
        .map((e) => e.trim());
    if (sections.first != 'mx.google.com') return null;
    final method = RegExp(r'^dmarc\s*=');
    final results = sections.skip(1).where(method.hasMatch).toList();
    if (results.length != 1 ||
        !RegExp(r'^dmarc\s*=\s*pass(?:\s|$)').hasMatch(results.single)) {
      return null;
    }
    final fields = RegExp(r'(?:^|\s)header\.from\s*=\s*(\S+)')
        .allMatches(results.single)
        .toList();
    if (fields.length != 1) return null;
    final domain = fields.single[1]!;
    if (domain.contains('@') || !MailFilter._sender.hasMatch(domain)) {
      return null;
    }
    return domain;
  }

  bool get authentic {
    final header = _headers['from'] ?? '';
    if (_uncertain || !RegExp(r'^[^@]*@[^@]+$').hasMatch(header)) return false;
    final domain = sender.split('@').last;
    if (domain.isEmpty) return false;
    final dmarc = _verifiedDomain(_headers['authentication-results'] ?? '');
    return dmarc != null && (domain == dmarc || domain.endsWith('.$dmarc'));
  }
}

/// Gmail REST v1. A page is checkpointed by the caller only after all of its
/// operations are durably classified or have entered manual review.
class GmailApi {
  GmailApi(this.session, this.client, {this.reader = const DeviceDocuments()});
  final GoogleSession session;
  final http.Client client;
  final DeviceDocuments reader;
  static const _headers = ['From', 'Subject', 'Authentication-Results'];
  static String _id(String id) {
    if (!RegExp(r'^[A-Za-z0-9_-]{1,512}$').hasMatch(id)) {
      throw const FormatException('id');
    }
    return id;
  }

  Future<MailJson> _get(
    String path, [
    Map<String, dynamic>? query,
    int limit = 2097152,
  ]) {
    final uri = Uri.https(
      'gmail.googleapis.com',
      '/gmail/v1/users/me/$path',
      query,
    );
    return session.send(uri, (req) => requestJson(client, req, limit: limit));
  }

  Future<String> profile() async {
    final data = await _get('profile', {'fields': 'emailAddress,historyId'});
    final email = data['emailAddress'];
    if (email is! String ||
        googleKey(GoogleService.gmail, email) != session.key) {
      throw const ServiceFailure('wrong_account');
    }
    return historyId(data['historyId']);
  }

  static String historyId(Object? value) {
    if (value is! String || !RegExp(r'^\d{1,32}$').hasMatch(value)) {
      throw const ServiceFailure('bad_response');
    }
    return value;
  }

  Future<MailJson> find(MailFilter filter, String? page) => _get('messages', {
    'q': filter.query,
    'maxResults': '40',
    'fields': 'messages(id),nextPageToken',
    'pageToken': ?page,
  });
  Future<MailJson> history(String cursor, String? page) => _get('history', {
    'startHistoryId': historyId(cursor),
    'historyTypes': 'messageAdded',
    'maxResults': '40',
    'fields': 'history(messagesAdded(message(id))),historyId,nextPageToken',
    'pageToken': ?page,
  });
  Future<MailEnvelope> envelope(String id) async => MailEnvelope(
    await _get('messages/${_id(id)}', {
      'format': 'metadata',
      'metadataHeaders': _headers,
      'fields': 'id,labelIds,internalDate,payload(headers),sizeEstimate',
    }),
  );
  Future<MailJson> full(String id) => _get('messages/${_id(id)}', {
    'format': 'full',
    'fields': 'id,payload',
  }, 12 * 1024 * 1024);
  Future<Uint8List> _attachment(String message, String id) async {
    final data = await _get(
      'messages/${_id(message)}/attachments/${_id(id)}',
      null,
      16 * 1024 * 1024,
    );
    return _decode(data['data']);
  }

  static Uint8List _decode(Object? data) {
    if (data is! String || data.isEmpty || data.length > 16 * 1024 * 1024) {
      throw const FormatException('part');
    }
    return base64Url.decode(base64Url.normalize(data));
  }

  static List<(String, MailJson)> _parts(MailJson data) {
    final parts = <(String, MailJson)>[];
    int nodes = 0;
    void collect(Object? object, int depth) {
      if (depth > 10 || ++nodes > 100 || object is! MailJson) {
        throw const FormatException('mime');
      }
      final type = (object['mimeType']?.toString() ?? '')
          .toLowerCase()
          .split(';')
          .first
          .trim();
      final body = object['body'];
      final filename = (object['filename']?.toString() ?? '').toLowerCase();
      if (body is MailJson &&
          (body['data'] != null || body['attachmentId'] != null) &&
          (const {
                'text/plain',
                'text/html',
                'application/json',
                'application/pdf',
                'image/png',
                'image/jpeg',
                'image/webp',
              }.contains(type) ||
              (type == 'application/octet-stream' &&
                  RegExp(r'\.(pdf|json|txt|jpg|jpeg|png)$')
                      .hasMatch(filename)))) {
        parts.add((type, body));
      }
      final children = object['parts'];
      if (children is List && type.startsWith('multipart/')) {
        for (final node in children) {
          collect(node, depth + 1);
        }
      }
    }

    collect(data['payload'], 0);
    // Prefer machine-readable attachments and data parts. Skip small tracking
    // pixels, icons, inline brand images and unsupported archives.
    int rank(String s) => switch (s) {
      'application/json' => 0,
      'text/html' => 1,
      'text/plain' => 2,
      'application/pdf' => 3,
      'application/octet-stream' => 4,
      _ => 5,
    };
    parts.sort((a, b) => rank(a.$1).compareTo(rank(b.$1)));
    return parts;
  }

  /// Refetch text alternatives on request. Receipt links can contain private
  /// identifiers, so the review queue stores neither the link nor the body.
  Future<List<Uri>> linksFor(String id) async {
    final matches = <Uri>{};
    var remaining = 2 * 1024 * 1024;
    for (final (mime, body) in _parts(await full(id)).take(9)) {
      if (!mime.startsWith('text/') ||
          (body['size'] as int? ?? 0) > remaining) {
        continue;
      }
      try {
        final attachment = body['attachmentId'];
        final bytes = attachment is String
            ? await _attachment(id, attachment)
            : _decode(body['data']);
        remaining -= bytes.length;
        if (remaining < 0) break;
        matches.addAll(
          OfdLink.extract(DocumentInput(bytes, type: mime).decode()),
        );
        if (matches.length >= 6) break;
      } on FormatException {
        continue;
      }
    }
    return matches.take(6).toList();
  }

  Future<FinanceDraft> receipt(
    String id,
    MailEnvelope envelope,
    String account,
  ) async {
    final data = await full(id);
    final parts = _parts(data);
    bool hasLink = false;
    final candidates = <FinanceDraft>[];
    int budget = 16 * 1024 * 1024;
    int attempts = 0;
    bool conflict = false;
    for (final (mime, body) in parts) {
      if (mime.startsWith('image/') &&
          ((body['size'] as int? ?? 0) < 10000 ||
              candidates.any((d) => d.items.isNotEmpty))) {
        continue;
      }
      if (++attempts > ReceiptEvidence.maxParts) {
        conflict = true;
        break;
      }
      if ((body['size'] as int? ?? 0) > budget) {
        conflict = true;
        continue;
      }
      try {
        final attachment = body['attachmentId'];
        final bytes = attachment is String
            ? await _attachment(id, attachment)
            : _decode(body['data']);
        budget -= bytes.length;
        if (budget < 0) {
          conflict = true;
          break;
        }
        final input = DocumentInput(bytes, type: mime);
        final drafts = await reader.receipts(
          input,
          source: DraftSource.gmail,
          received: envelope.received,
          accountId: account,
          onContent: mime.startsWith('text/')
              ? (value) {
                  if (!hasLink && OfdLink.extract(value).isNotEmpty) {
                    hasLink = true;
                  }
                }
              : null,
        );
        if (drafts.length > 1) {
          throw const FormatException('multiple_receipts');
        }
        for (final d in drafts) {
          // A structured bank/assistant import cannot originate from email.
          if (d.source != DraftSource.gmail || !d.hasReceipt) continue;
          if (candidates.length == ReceiptEvidence.maxParts) {
            conflict = true;
            break;
          }
          candidates.add(d);
        }
      } on ServiceFailure {
        rethrow;
      } on Exception catch (error) {
        if (error is FormatException &&
            const {
              'multiple_qr',
              'multiple_receipts',
            }.contains(error.message)) {
          throw const FormatException('multiple_receipts');
        }
        if (error is FormatException && error.message == 'hidden_number') {
          conflict = true;
        }
        // A MIME alternative may have no receipt at all.
        if (mime == 'application/pdf' || mime == 'application/json') {
          conflict = true;
        }
      }
    }
    if (candidates.isEmpty) {
      throw FormatException(hasLink ? 'ofd_link' : 'unrecognized');
    }
    final best = ReceiptEvidence.reconcile(candidates);
    // A plausible amount in a newsletter is insufficient to debit an account.
    final fiscal = best.fiscal && best.fn!.length >= 10 && best.fd!.isNotEmpty;
    final outside = best.date.isAfter(
      envelope.received.add(const Duration(days: 2)),
    );
    return best.copyWith(
      gmailAccount: session.key,
      messageId: id,
      accountId: account,
      needsReview:
          best.needsReview ||
          !envelope.authentic ||
          !fiscal ||
          outside ||
          conflict,
    );
  }
}

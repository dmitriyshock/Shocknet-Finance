import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:http/http.dart' as http;
import 'package:monekin/core/database/utils/minor_units.dart';
import 'package:monekin/core/models/imports/draft.dart';

import 'documents.dart';
import 'network.dart';

/// Receipt URLs can act as bearer credentials. Keep them in memory only.
/// Accepted public document paths are intentionally narrower than the set
/// of senders: no shorteners, scripts, fragments, redirects or subdomains.
abstract final class OfdLink {
  static final _textUrl = RegExp(
    r'''(?:^|[\s(\["'«])((?:https)://[^\s<>"'»]{1,2040})(?=$|[\s<>"'»])''',
    caseSensitive: false,
  );
  static final _simplePath = RegExp(r'^/[a-zA-Z0-9._~/-]{0,1024}$');
  static final _taxAmount = RegExp(r'^\d{1,12}(?:[.,]\d{1,2})?$');
  static final _digits = RegExp(r'^\d{1,24}$');
  static final _ticket = RegExp(
    r'^/(?:rec|receipt|ticket)/[A-Za-z0-9_-]{6,512}(?:\.pdf)?/?$',
    caseSensitive: false,
  );

  static bool supported(Uri uri) {
    final s = uri.toString();
    if (s.length > 2048 ||
        uri.scheme != 'https' ||
        !uri.hasAuthority ||
        uri.hasPort ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        uri.authority != uri.host ||
        !_simplePath.hasMatch(uri.path) ||
        s.contains('..') ||
        uri.path.contains('//') ||
        RegExp(r'%[0-9a-f]{2}', caseSensitive: false).hasMatch(s)) {
      return false;
    }
    switch (uri.host) {
      case 'receipt.taxcom.ru':
        if (!const {
          '/',
          '/receipt/index',
          '/receipt/index/',
        }.contains(uri.path.toLowerCase())) {
          return false;
        }
        final params = uri.queryParametersAll;
        return params.length == 2 &&
            params.values.every((v) => v.length == 1) &&
            _digits.hasMatch(params['fp']?.firstOrNull ?? '') &&
            _taxAmount.hasMatch(params['s']?.firstOrNull ?? '') &&
            RegExp(r'^[fps\d.,=&]+$').hasMatch(uri.query);
      case 'check.ofd.ru':
      case 'consumer.1-ofd.ru':
        return !uri.hasQuery && _ticket.hasMatch(uri.path);
      default:
        return false;
    }
  }

  /// Parsing an email has no network side effects. Links in script, style,
  /// image and form attributes are not candidate documents.
  static List<Uri> extract(String input) {
    if (input.length > 500000 || !input.toLowerCase().contains('https://')) {
      return const [];
    }
    final found = <Uri>{};
    void add(String raw) {
      if (found.length >= 6 ||
          raw.length > 2048 ||
          raw.contains('..') ||
          raw.contains('%') ||
          raw.contains('@') ||
          raw.contains(r'\') ||
          raw.contains('#') ||
          RegExp(r'[^\x21-\x7e]').hasMatch(raw)) {
        return;
      }
      final uri = Uri.tryParse(raw);
      if (uri != null && supported(uri)) found.add(uri);
    }

    void text(String raw) {
      for (final m in _textUrl.allMatches(raw).take(100)) {
        add(m[1]!.replaceFirst(RegExp(r'[),.;!\]]+$'), ''));
      }
    }

    if (RegExp(r'<[a-z!]', caseSensitive: false).hasMatch(input)) {
      final root = html.parseFragment(input);
      int budget = 12000;
      void visit(dom.Node node, int depth) {
        if (depth > 48 || --budget < 0 || found.length >= 6) return;
        if (node is dom.Text) {
          text(node.data);
          return;
        }
        if (node is dom.Element) {
          if (const {
            'script',
            'style',
            'svg',
            'iframe',
            'object',
            'form',
            'template',
            'head',
            'a',
            'noscript',
          }.contains(node.localName)) {
            if (node.localName == 'a') {
              add((node.attributes['href'] ?? '').trim());
            }
            return;
          }
        }
        for (final child in node.nodes) {
          if (budget <= 0) break;
          visit(child, depth + 1);
        }
      }

      visit(root, 0);
    } else {
      text(input);
    }
    return found.toList();
  }

  /// Invoke only after confirming the destination in the foreground. This
  /// client is isolated from Google sessions. No cookies or account headers.
  static Future<FinanceDraft> download(
    Uri link, {
    required DraftSource source,
    String? accountId,
    DateTime? received,
    DeviceDocuments documents = const DeviceDocuments(),
    http.Client? client,
  }) async {
    if (!supported(link)) throw const ServiceFailure('untrusted_origin');
    final isolated = client ?? http.Client();
    try {
      const timeout = Duration(seconds: 20);
      final request = http.Request('GET', link)
        ..headers['Accept'] =
            'application/pdf, application/json, text/html, text/plain'
        ..headers['Cache-Control'] = 'no-store';
      final response = await sendChecked(isolated, request, timeout: timeout);
      final type = response.headers['content-type']
          ?.split(';')
          .first
          .toLowerCase()
          .trim();
      const limit = 8 * 1024 * 1024;
      if (response.statusCode != 200 ||
          (response.contentLength ?? 0) > limit ||
          !const {
            'text/plain',
            'text/html',
            'application/json',
            'application/pdf',
            'application/octet-stream',
          }.contains(type)) {
        await response.stream.listen(null).cancel();
        throw const FormatException('document');
      }
      final bytes = await boundedBytes(response.stream, limit).timeout(timeout);
      final file = DocumentInput(bytes, type: type!);
      if (file.kind != DocumentKind.text && file.kind != DocumentKind.pdf) {
        throw const FormatException('document');
      }
      final drafts = await documents.receipts(
        file,
        source: source,
        accountId: accountId,
        received: received,
      );
      if (drafts.length != 1) throw const FormatException('document');
      final d = drafts.single;
      if (!d.hasReceipt ||
          d.source != source ||
          (d.kind != FlowKind.expense && d.kind != FlowKind.refund) ||
          d.bankId != null ||
          d.destinationId != null ||
          d.payments.isNotEmpty) {
        throw const FormatException('document');
      }
      if (link.host == 'receipt.taxcom.ru') {
        final p = link.queryParameters;
        if ((d.fp != null && p['fp'] != d.fp) ||
            MinorUnits.parse(p['s']!) != d.totalMinor) {
          throw const FormatException('mismatch');
        }
      }
      return d.copyWith(needsReview: true);
    } on Exception {
      // Never pass a request URI, mail subject or response body to a logger.
      throw const ServiceFailure('ofd_document');
    } finally {
      if (client == null) isolated.close();
    }
  }
}

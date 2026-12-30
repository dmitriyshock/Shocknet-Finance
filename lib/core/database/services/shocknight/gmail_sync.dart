import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/models/imports/draft.dart';
import 'package:monekin/core/services/shocknight/documents.dart';
import 'package:monekin/core/services/shocknight/gmail_api.dart';
import 'package:monekin/core/services/shocknight/google_access.dart';
import 'package:monekin/core/services/shocknight/network.dart';

import 'cloud_links.dart';
import 'ledger_service.dart';
import 'queries.dart';

typedef MailProgress = ({int imported, int review, int skipped, bool more});

class GmailSync {
  GmailSync(
    this.links, {
    this.reader = const DeviceDocuments(),
    http.Client? client,
  }) : client = client ?? http.Client();
  final CloudLinks links;
  final DeviceDocuments reader;
  final http.Client client;
  AppDB get db => links.db;
  void close() => client.close();
  GmailApi _api(GoogleSession session) =>
      GmailApi(session, client, reader: reader);

  Future<String> configure({
    required String account,
    required MailFilter filter,
    String? key,
    bool automatic = true,
    int minutes = 30,
  }) => CloudLock(db).run(() async {
    if (minutes < 15 || minutes > 44640) {
      throw const FormatException('frequency');
    }
    final target = await db.firstRow(
      "SELECT id FROM accounts WHERE id=? AND currencyId='RUB' AND type='money' AND isSaving=0 AND closingDate IS NULL",
      [account],
    );
    if (target == null) throw const ServiceFailure('account');
    final session = await links.open(
      GoogleService.gmail,
      key: key,
      interactive: true,
    );
    await _api(session).profile();
    await links.remember(session);
    await db.writeSql(
      db.sfSync,
      '''
       INSERT INTO sf_sync(id,account_id,since,until_date,senders,frequency)
       VALUES(?,?,?,?,?,?)
       ON CONFLICT(id) DO UPDATE SET account_id=excluded.account_id,since=excluded.since,
         until_date=excluded.until_date,senders=excluded.senders,frequency=excluded.frequency,
         next_page=NULL,cursor=NULL,last_error=NULL,last_success=NULL
       WHERE sf_sync.account_id IS NOT excluded.account_id
          OR sf_sync.since IS NOT excluded.since
          OR sf_sync.until_date IS NOT excluded.until_date
          OR sf_sync.senders IS NOT excluded.senders
    ''',
      [
        session.key,
        account,
        filter.since?.toUtc().toIso8601String(),
        filter.until?.toUtc().toIso8601String(),
        filter.senders.join('\n'),
        minutes,
      ],
    );
    await links.updateJob(session.key, enabled: automatic, frequency: minutes);
    return session.key;
  });

  /// Pausing a mailbox must work offline or after permission expiry.
  /// Never start an interactive grant or scan the inbox from this action.
  Future<void> setAutomatic(String key, {required bool enabled}) =>
      CloudLock(db).run(() async {
        final row = await links.link(key);
        if (!key.startsWith('gmail:') || row == null) {
          throw const ServiceFailure('wrong_account');
        }
        if (enabled) {
          if (row.accountId == null) throw const ServiceFailure('account');
          if (await links.email(key) == null) {
            throw const ServiceFailure('reauthorize');
          }
        }
        await links.updateJob(key, enabled: enabled, frequency: row.frequency);
      });

  static MailFilter filterFor(SfSyncData row) => MailFilter(
    since: DateTime.tryParse(row.since ?? '')?.toLocal(),
    until: DateTime.tryParse(row.untilDate ?? '')?.toLocal(),
    senders: row.senders.split('\n'),
  );

  /// Called only from the foreground review menu. Uses the stored mailbox
  /// binding, never a message id supplied in an external document.
  Future<({List<Uri> links, String account, DateTime received})> receiptLinks(
    String reviewId,
  ) => CloudLock(db).run(() async {
    final pending = await db.firstRow(
      "SELECT account_key,message_id FROM sf_imports WHERE id=? AND source='gmail' AND state IN ('review','failed')",
      [reviewId],
    );
    final key = pending?.readNullable<String>('account_key');
    final id = pending?.readNullable<String>('message_id');
    if (key == null || !key.startsWith('gmail:') || id == null) {
      throw const ServiceFailure('cancel');
    }
    final row = await links.link(key);
    if (row == null || row.accountId == null) {
      throw const ServiceFailure('reauthorize');
    }
    final api = _api(
      await links.open(GoogleService.gmail, key: key, interactive: true),
    );
    final envelope = await api.envelope(id);
    if (!filterFor(row).accepts(envelope, searchHit: true)) {
      throw const ServiceFailure('permission');
    }
    if ((envelope.data['sizeEstimate'] as int? ?? 0) > 24 * 1024 * 1024) {
      throw const ServiceFailure('too_large');
    }
    return (
      links: await api.linksFor(id),
      account: row.accountId!,
      received: envelope.received,
    );
  });

  Future<MailProgress> refresh(
    String key, {
    bool interactive = false,
    bool background = false,
    String? retryId,
    int pageLimit = 10,
    Duration timeLimit = const Duration(minutes: 7),
    void Function(MailProgress)? onProgress,
    bool Function()? shouldStop,
  }) async {
    final lease = CloudLock(db);
    final timer = Stopwatch()..start();
    bool paused() => timer.elapsed >= timeLimit || shouldStop?.call() == true;
    try {
      return await lease.run(() async {
        final row = await links.link(key);
        if (row == null ||
            !key.startsWith('gmail:') ||
            (background && row.enabled == 0)) {
          throw const ServiceFailure('cancel');
        }
        final account = row.accountId;
        if (account == null) throw const ServiceFailure('account');
        final session = await links.open(
          GoogleService.gmail,
          key: key,
          interactive: interactive,
        );
        final gmail = _api(session);
        final filter = filterFor(row);
        int imported = 0, review = 0, skipped = 0;
        MailProgress counts(bool remaining) => (
          imported: imported,
          review: review,
          skipped: skipped,
          more: remaining,
        );
        final ledger = LedgerService(db);

        Future<void> process(
          String id, {
          required bool searchHit,
          String? retry,
        }) async {
          final old = await db.firstRow(
            'SELECT id,state FROM sf_imports WHERE account_key=? AND message_id=?',
            [key, id],
          );
          if (retry == null && old != null && old.data['state'] != 'failed') {
            skipped++;
            return;
          }
          String subject = '';
          Future<void> record(String reason, {bool retryable = false}) async {
            await lease.check();
            await ledger.recordProblem(
              source: DraftSource.gmail,
              subject: subject,
              reason: reason,
              accountKey: key,
              messageId: id,
              retryable: retryable,
            );
            review++;
          }

          try {
            final envelope = await gmail.envelope(id);
            if (!filter.accepts(envelope, searchHit: searchHit)) {
              skipped++;
              return;
            }
            subject = envelope.subject;
            if ((envelope.data['sizeEstimate'] as int? ?? 0) >
                24 * 1024 * 1024) {
              await record('too_large');
              return;
            }
            final draft = await gmail.receipt(id, envelope, account);
            await lease.check();
            final result = await ledger.save(
              filter.mayPost(envelope)
                  ? draft
                  : draft.copyWith(needsReview: true),
              reviewId: retry,
            );
            switch (result.state) {
              case ImportState.imported:
              case ImportState.linked:
                imported++;
              case ImportState.review:
                review++;
              default:
                skipped++;
            }
          } on ServiceFailure catch (e) {
            if (e.status == 404 || e.status == 410) {
              skipped++;
              return;
            }
            if (e.code == 'too_large') {
              await record('too_large');
              return;
            }
            if (e.code == 'cancel' ||
                e.code == 'reauthorize' ||
                e.status == 403 ||
                e.status == 429) {
              rethrow;
            }
            if (subject.isNotEmpty) await record('network', retryable: true);
            rethrow;
          } on FormatException catch (e) {
            await record(switch (e.message) {
              'account_date' || 'account' => 'account',
              'ofd_link' => 'ofd_link',
              'multiple_receipts' => 'multiple_receipts',
              _ => 'unrecognized',
            });
          } on http.ClientException {
            if (subject.isNotEmpty) await record('network', retryable: true);
            rethrow;
          }
        }

        if (retryId != null) {
          final pending = await db.firstRow(
            "SELECT message_id FROM sf_imports WHERE id=? AND account_key=? AND state IN ('review','failed')",
            [retryId, key],
          );
          if (pending == null) throw const ServiceFailure('cancel');
          await process(
            pending.read<String>('message_id'),
            searchHit: true,
            retry: retryId,
          );
          return counts(false);
        }

        String? cursor = row.cursor;
        String? page;
        String? anchor;
        int scanned = 0;
        String? prefix;
        final resume = row.nextPage;
        if (resume != null) {
          final progress = jsonDecode(resume) as MailJson;
          page = progress['page'] as String?;
          anchor = progress['anchor'] as String?;
          scanned = progress['scanned'] as int? ?? 0;
          prefix = progress['prefix'] as String?;
        }
        int resets = 0;
        for (int count = 0; count < pageLimit;) {
          if (paused()) return counts(true);
          // Capture the history watermark before a full mailbox scan. Additions
          // arriving on any later page are subsequently seen by history.list.
          final initial = cursor == null;
          if (initial) anchor ??= await gmail.profile();
          MailJson data;
          try {
            data = initial
                ? await gmail.find(filter, page)
                : await gmail.history(cursor, page);
          } on ServiceFailure catch (e) {
            if (resets == 0 &&
                ((e.status == 404 && !initial) ||
                    (e.status == 400 && page != null))) {
              resets++;
              if (e.status == 404) cursor = null;
              page = null;
              anchor = null;
              scanned = 0;
              prefix = null;
              await db.writeSql(
                db.sfSync,
                'UPDATE sf_sync SET cursor=?,next_page=NULL WHERE id=?',
                [cursor, key],
              );
              continue;
            }
            rethrow;
          }
          final ids = <String>{};
          if (initial) {
            for (final msg in data['messages'] as List? ?? const []) {
              if (msg is! MailJson || msg['id'] is! String) {
                throw const ServiceFailure('bad_response');
              }
              ids.add(msg['id'] as String);
            }
          } else {
            for (final item in data['history'] as List? ?? const []) {
              for (final added in item['messagesAdded'] as List? ?? const []) {
                final id = added['message']?['id'];
                if (id is! String) throw const ServiceFailure('bad_response');
                ids.add(id);
              }
            }
          }

          // An opaque page token does not freeze Gmail's listing. Reuse an
          // offset only after checking the exact ordered prefix again. Store
          // no raw identifiers, senders or subjects of unrelated messages.
          String digest(int n) => fingerprint('page', ids.take(n));
          final offset =
              scanned > 0 && scanned <= ids.length && prefix == digest(scanned)
              ? scanned
              : 0;
          scanned = 0;
          prefix = null;
          int completed = offset;
          Future<void> checkpoint() async {
            await lease.check();
            final state = {
              'page': ?page,
              'anchor': ?anchor,
              if (completed > 0) ...{
                'scanned': completed,
                'prefix': digest(completed),
              },
            };
            await db.writeSql(
              db.sfSync,
              'UPDATE sf_sync SET next_page=? WHERE id=?',
              [jsonEncode(state), key],
            );
          }

          if (initial && page == null && offset == 0) await checkpoint();
          try {
            for (final id in ids.skip(offset)) {
              if (paused()) {
                await checkpoint();
                return counts(true);
              }
              await process(id, searchHit: initial);
              completed++;
              onProgress?.call(counts(true));
            }
          } catch (_) {
            // The failed item is retried. Never move the mailbox watermark
            // forward until every page has been durably processed.
            if (completed > offset) await checkpoint();
            rethrow;
          }
          await lease.check();
          final next = data['nextPageToken'] as String?;
          if (next == null) {
            final watermark = GmailApi.historyId(
              initial ? anchor : data['historyId'],
            );
            await db.writeSql(
              db.sfSync,
              'UPDATE sf_sync SET cursor=?,next_page=NULL,last_success=?,last_error=NULL WHERE id=?',
              [watermark, utcNow(), key],
            );
            return counts(false);
          }
          if (next.isEmpty || next.length > 4096 || next == page) {
            throw const ServiceFailure('bad_response');
          }
          await db.writeSql(
            db.sfSync,
            'UPDATE sf_sync SET next_page=? WHERE id=?',
            [
              jsonEncode({'page': next, 'anchor': anchor}),
              key,
            ],
          );
          page = next;
          count++;
          if (paused()) break;
        }
        return counts(true);
      });
    } catch (e) {
      await links.error(key, e);
      rethrow;
    }
  }
}

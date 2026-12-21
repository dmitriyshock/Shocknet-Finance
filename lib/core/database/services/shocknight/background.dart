import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:monekin/core/database/app_db.dart';

import 'backup_service.dart';
import 'cloud_links.dart';
import 'gmail_sync.dart';

/// Entry from the one-shot engine hosted by AndroidX WorkManager. Never calls
/// interactive authorization, records prompts, or starts foreground reminders.
Future<void> runFinanceJob() async {
  WidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.shocknight.finance/worker');
  final key = await channel.invokeMethod<String>('ready');
  final db = AppDB.instance;
  var retry = false;
  try {
    if (key == null) return;
    final links = CloudLinks(db);
    final config = await links.link(key);
    if (config == null || config.enabled == 0) return;
    if (key.startsWith('drive:')) {
      final backup = BackupService(links);
      try {
        await backup.backup(key, background: true);
      } finally {
        backup.close();
      }
    } else if (key.startsWith('gmail:')) {
      final service = GmailSync(links);
      try {
        final page = await service.refresh(
          key,
          background: true,
          pageLimit: 100,
        );
        retry = page.more;
      } finally {
        service.close();
      }
    }
  } catch (e) {
    retry = const {
      'busy',
      'network',
      'limit',
    }.contains(CloudLinks.errorCode(e));
  } finally {
    try {
      await db.close();
    } finally {
      await channel.invokeMethod<void>('done', retry);
    }
  }
}

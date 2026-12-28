import 'package:monekin/core/database/services/shocknight/cloud_links.dart';
import 'package:monekin/core/services/shocknight/network.dart';

import 'components.dart';

String cloudReason(String? code) => switch (code) {
  'backup_password' => t.sf.backup_invalid,
  'integrity' => t.sf.backup_integrity,
  'restored' => t.sf.backup_disconnected,
  'wrong_account' => t.sf.wrong_account,
  'reauthorize' || 'google_auth' => t.sf.permission_needed,
  'google_setup' => t.sf.google_setup,
  'local_clear' => t.sf.google_clear_error,
  'permission' => t.sf.no_permission,
  'network' => t.sf.no_network,
  'limit' => t.sf.limit,
  'busy' => t.sf.busy,
  'schedule' => t.sf.schedule_error,
  'account' => t.sf.select_account,
  'too_large' => t.sf.too_large,
  'format' => t.sf.invalid,
  _ => t.sf.error,
};

void cloudError(BuildContext context, Object error) {
  if (error is ServiceFailure && error.code == 'cancel') return;
  inform(context, cloudReason(CloudLinks.errorCode(error)));
}

String syncLabel(SfSyncData row) {
  if (row.lastError != null) return cloudReason(row.lastError);
  if (row.nextPage != null) return t.sf.mail_pending;
  if (row.lastSuccess == null) return t.sf.never;
  final date = DateTime.tryParse(row.lastSuccess!)?.toLocal();
  return date == null ? t.sf.never : dateLabel(date, time: true);
}

Future<bool> forgetGoogle(
  BuildContext context,
  CloudLinks links,
  String id, {
  bool revoke = false,
}) async {
  if (!await confirmAction(
    context,
    revoke ? t.sf.revoke : t.sf.disconnect,
    revoke ? t.sf.revoke_info : t.sf.disconnect_info,
    action: revoke ? t.sf.revoke : t.sf.disconnect,
    danger: true,
  )) {
    return false;
  }
  try {
    await links.disconnect(id, revoke: revoke);
    return true;
  } catch (e) {
    if (context.mounted) cloudError(context, e);
    return e is ServiceFailure && e.code == 'local_clear';
  }
}

class CloudIdentity extends StatelessWidget {
  const CloudIdentity(
    this.email,
    this.label, {
    super.key,
    this.icon = Icons.alternate_email_rounded,
  });
  final String? email;
  final String label;
  final IconData icon;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      IconBubble(icon),
      const SizedBox(width: 12),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              email ?? t.sf.google_account,
              style: context.subhead,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 3),
            Text(label, style: context.caption),
          ],
        ),
      ),
    ],
  );
}

class BusyBody extends StatelessWidget {
  const BusyBody(this.label, {super.key, this.detail, this.onStop});
  final String label;
  final String? detail;
  final VoidCallback? onStop;
  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox.square(
            dimension: 32,
            child: CircularProgressIndicator(strokeWidth: 3),
          ),
          const SizedBox(height: 22),
          Text(label, textAlign: TextAlign.center, style: context.subhead),
          if (detail != null) ...[
            const SizedBox(height: 8),
            Text(detail!, style: context.caption, textAlign: TextAlign.center),
          ],
          if (onStop != null)
            TextButton(onPressed: onStop, child: Text(t.sf.cancel)),
        ],
      ),
    ),
  );
}

/// Keeps the same route even if another navigator (the screen lock, for
/// example) is above it when a long local operation completes.
Future<T> whileBusy<T>(
  BuildContext context,
  String title,
  Future<T> Function() task,
) async {
  final navigator = Navigator.of(context);
  final route = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) =>
        PopScope(canPop: false, child: Dialog(child: BusyBody(title))),
  );
  navigator.push(route);
  try {
    return await task();
  } finally {
    if (navigator.mounted && route.isActive) navigator.removeRoute(route);
  }
}

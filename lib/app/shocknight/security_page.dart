import 'package:monekin/core/database/services/user-setting/app_lock_service.dart';

import 'components.dart';
import 'pin_pad.dart';

class SecurityPage extends StatefulWidget {
  const SecurityPage({super.key});
  @override
  State<SecurityPage> createState() => _SecurityPageState();
}

class _SecurityPageState extends State<SecurityPage> {
  final lock = AppLockService.instance;
  bool pending = false;
  bool saving = false;

  Future<void> guard(Future<void> Function() task) async {
    if (pending || lock.isLocked.value) return;
    setState(() => pending = true);
    try {
      await task();
    } catch (_) {
      if (mounted) inform(context, t.sf.pin_error);
    } finally {
      if (mounted) {
        setState(() {
          pending = false;
          saving = false;
        });
      }
    }
  }

  Future<bool> device() async {
    final result = await lock.authenticate(t.sf.lock_prompt);
    if (!mounted || lock.isLocked.value) return false;
    if (result == AppLockAuthResult.success) return true;
    inform(
      context,
      result == AppLockAuthResult.noCredentials
          ? t.sf.lock_setup
          : t.sf.lock_fail,
    );
    return false;
  }

  Future<String?> pin({bool create = false}) => sheet<String>(
    context,
    (ctx) => SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 24),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (create) ...[
              Text(
                t.sf.pin_hint,
                style: ctx.caption,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 18),
            ],
            PinPad(
              create: create,
              onSuccess: (value) => Navigator.pop(ctx, value),
            ),
            if (!create && lock.deviceEnabled)
              TextButton.icon(
                onPressed: () => Navigator.pop(ctx, 'device'),
                icon: const Icon(Icons.fingerprint),
                label: Text(t.sf.pin_other),
              ),
          ],
        ),
      ),
    ),
  );

  Future<bool> reauthenticate() async {
    if (lock.isLocked.value || !mounted) return false;
    if (!lock.pinEnabled) return !lock.deviceEnabled || await device();
    final code = await pin();
    if (!mounted || code == null || lock.isLocked.value) return false;
    return code != 'device' || (lock.deviceEnabled && await device());
  }

  Future<void> changePin() async {
    if (!await reauthenticate() || !mounted) return;
    final value = await pin(create: true);
    if (value == null || !mounted || lock.isLocked.value) return;
    setState(() => saving = true);
    await lock.setPin(value);
    if (mounted) inform(context, t.sf.pin_ok);
  }

  Future<void> removePin() async {
    if (!await confirmAction(
      context,
      t.sf.pin_remove,
      t.sf.pin_remove_hint,
      danger: true,
    )) {
      return;
    }
    if (!await reauthenticate() || !mounted) return;
    await lock.setPin(null);
  }

  Future<void> toggleDevice() async {
    if (lock.deviceEnabled) {
      if (!await reauthenticate() || !mounted) return;
      await lock.setEnabled(false);
    } else {
      // Adding the device as another way in also requires the existing PIN.
      if (!await reauthenticate() || !mounted || !await device()) return;
      await lock.setEnabled(true);
    }
  }

  Future<void> clear() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => const _EraseDialog(),
    );
    if (confirmed != true || !mounted) return;
    if (!await reauthenticate() || !mounted) return;
    var dispatched = false;
    try {
      dispatched = await lock.eraseLocal();
    } catch (_) {
      dispatched = false;
    }
    if (mounted && !dispatched) inform(context, t.sf.erase_failed);
  }

  @override
  Widget build(BuildContext context) {
    final s = t.sf;
    VoidCallback? action(Future<void> Function() task) =>
        pending ? null : () => guard(task);
    return PageFrame(
      s.security,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 10, 18, 24),
        children: [
          Text(s.privacy_key, style: context.subhead),
          const SizedBox(height: 8),
          Text(s.lock_hint, style: context.caption),
          const SizedBox(height: 14),
          Panel(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              children: [
                SettingRow(
                  Icons.pin_outlined,
                  lock.pinEnabled ? s.pin_change : s.pin_new,
                  action(changePin),
                  detail: lock.pinEnabled ? s.lock_on : s.pin_short,
                ),
                if (lock.pinEnabled)
                  SettingRow(
                    Icons.lock_open_outlined,
                    s.pin_remove,
                    action(removePin),
                  ),
                const Divider(height: 12, indent: 16, endIndent: 16),
                SettingRow(
                  Icons.fingerprint_rounded,
                  s.lock_device,
                  action(toggleDevice),
                  detail: s.lock_device_hint,
                  trailing: Switch.adaptive(
                    value: lock.deviceEnabled,
                    onChanged: pending ? null : (_) => guard(toggleDevice),
                  ),
                ),
              ],
            ),
          ),
          if (lock.isEnabled) ...[
            const SizedBox(height: 12),
            if (lock.pinEnabled && lock.deviceEnabled)
              Text(s.security_both, style: context.caption),
            const SizedBox(height: 10),
            FilledButton.tonalIcon(
              onPressed: pending ? null : () => lock.isLocked.value = true,
              icon: const Icon(Icons.lock_outline_rounded),
              label: Text(s.lock_now),
            ),
          ],
          if (saving)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: LinearProgressIndicator(),
            ),
          const SizedBox(height: 28),
          Text(s.privacy, style: context.subhead),
          const SizedBox(height: 10),
          Panel(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: SettingRow(
              Icons.delete_forever_outlined,
              s.erase,
              action(clear),
              color: context.tones.error,
              detail: s.erase_external,
            ),
          ),
        ],
      ),
    );
  }
}

class _EraseDialog extends StatefulWidget {
  const _EraseDialog();
  @override
  State<_EraseDialog> createState() => _EraseDialogState();
}

class _EraseDialogState extends State<_EraseDialog> {
  bool allowed = false;
  @override
  Widget build(BuildContext context) {
    final s = t.sf;
    return AlertDialog(
      scrollable: true,
      title: Text(s.erase_title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(s.erase_help),
          const SizedBox(height: 16),
          Text(s.erase_ack, style: context.subhead),
          const SizedBox(height: 8),
          TextField(
            autocorrect: false,
            enableSuggestions: false,
            textCapitalization: TextCapitalization.characters,
            onChanged: (v) =>
                setState(() => allowed = v.trim() == s.erase_phrase),
            decoration: const InputDecoration(border: OutlineInputBorder()),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(s.cancel),
        ),
        FilledButton(
          onPressed: allowed ? () => Navigator.pop(context, true) : null,
          style: FilledButton.styleFrom(
            backgroundColor: context.tones.error,
            foregroundColor: context.tones.onError,
          ),
          child: Text(s.erase),
        ),
      ],
    );
  }
}

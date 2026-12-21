import 'dart:async';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:monekin/core/services/shocknight/groq.dart';
import 'package:monekin/core/services/shocknight/model_request.dart';
import 'package:monekin/core/services/shocknight/network.dart';
import 'package:monekin/core/services/shocknight/plan_sign_in.dart';
import 'package:url_launcher/url_launcher.dart';

import 'cloud_ui.dart';
import 'components.dart';
import 'entry_editor.dart';

String aiLabel(AiProvider provider) => switch (provider) {
  AiProvider.chatgpt => 'ChatGPT',
  AiProvider.groq => 'Groq',
  _ => t.sf.only_device,
};

String aiReason(Object error, {bool groq = false}) {
  if (error is PlatformException && error.code == 'microphone') {
    return t.sf.microphone;
  }
  if (error is TimeoutException || error is http.ClientException) {
    return t.sf.no_network;
  }
  if (error is! ServiceFailure) return reasonFor(error);
  if (error.status == 401) return groq ? t.sf.key_invalid : t.sf.auth_failure;
  if (error.status == 429 ||
      error.code.contains('limit') ||
      error.code.contains('quota')) {
    return t.sf.ai_limit;
  }
  if (error.status != null && error.status! >= 500) return t.sf.no_network;
  if (error.code.contains('unsupported') || error.code.contains('model')) {
    return t.sf.model_error;
  }
  return switch (error.code) {
    'sign_in' ||
    'access_denied' ||
    'invalid_identity' ||
    'invalid_callback' ||
    'invalid_registration' ||
    'browser' ||
    'token_expired' ||
    'invalid_grant' => t.sf.auth_failure,
    'wrong_identity' => t.sf.wrong_account,
    'invalid_key' => t.sf.key_invalid,
    'no_key' => t.sf.key_needed,
    'duplicate_key' => t.sf.key_duplicate,
    'plan_permission' => t.sf.plan_denied,
    'audio' || 'speech' => t.sf.audio_missing,
    'too_large' => t.sf.too_large,
    'incomplete' || 'tool' => t.sf.incomplete,
    'network' => t.sf.no_network,
    _ => t.sf.error,
  };
}

Future<void> manageUsage(BuildContext context) async {
  try {
    if (await launchUrl(
      Uri.https('chatgpt.com', '/settings/usage'),
      mode: LaunchMode.externalApplication,
    )) {
      return;
    }
  } catch (_) {}
  if (context.mounted) inform(context, t.sf.no_network);
}

typedef _AiView = ({
  List<PlanSession> accounts,
  ModelSelection selection,
  List<GroqKey> keys,
  String? voice,
  String? chat,
  String whisper,
});

class AiSettingsPage extends StatefulWidget {
  const AiSettingsPage({super.key, this.access, this.client});
  final AiAccess? access;
  final http.Client? client;
  @override
  State<AiSettingsPage> createState() => _AiSettingsPageState();
}

class _AiSettingsPageState extends State<AiSettingsPage> {
  late final ai = widget.access ?? AiAccess.device;
  late final client = widget.client ?? http.Client();
  late final groq = GroqApi(ai.keys, client);
  late Future<_AiView> view = read();
  bool authorizing = false;
  Future<_AiView> read() async => (
    accounts: await ai.plan.profiles(),
    selection: await ai.selected(),
    keys: await ai.keys.list(),
    voice: await ai.keys.selected(GroqPurpose.voice),
    chat: await ai.keys.selected(GroqPurpose.chat),
    whisper: await ai.whisper(),
  );

  @override
  void dispose() {
    if (authorizing) ai.plan.cancelSignIn();
    if (widget.client == null) client.close();
    super.dispose();
  }

  void refresh() {
    if (mounted) {
      setState(() {
        view = read();
      });
    }
  }

  Future<void> run(Future<void> Function() action, {bool key = false}) async {
    try {
      await action();
    } catch (error) {
      if (mounted && !(error is ServiceFailure && error.code == 'cancel')) {
        inform(context, aiReason(error, groq: key));
      }
    } finally {
      refresh();
    }
  }

  Future<void> select(AiProvider provider, {PlanSession? profile}) =>
      run(() async {
        if (profile != null) {
          await ai.plan.select(profile.clientId);
          if (!profile.mayUsePlan) {
            if (mounted) inform(context, t.sf.plan_denied);
            return;
          }
          if (!profile.acknowledged && mounted) {
            await showDialog<void>(
              context: context,
              barrierDismissible: false,
              builder: (ctx) => AlertDialog(
                title: Text(t.sf.welcome_plan),
                content: Text(t.sf.plan_hint),
                actions: [
                  TextButton(
                    onPressed: () => manageUsage(ctx),
                    child: Text(t.sf.usage),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: Text(t.sf.got_it),
                  ),
                ],
              ),
            );
            await ai.plan.acknowledge(profile);
          }
        }
        if (!mounted) return;
        final models = await whileBusy(
          context,
          t.sf.choose_model,
          () => provider == AiProvider.chatgpt
              ? ai.plan.models()
              : groq.chatModels(),
        );
        if (models.isEmpty) throw const ServiceFailure('model');
        final current = await ai.selected();
        if (!mounted) return;
        final name = await choose<String>(
          context,
          t.sf.choose_model,
          models,
          selected: current.provider == provider ? current.model : null,
        );
        if (name == null || !mounted) return;
        if (!await confirmAction(
          context,
          '${aiLabel(provider)} · ${models[name]}',
          t.sf.provider_info,
          action: t.sf.grant_ai,
        )) {
          return;
        }
        await ai.enable(provider, name);
      }, key: provider == AiProvider.groq);

  Future<void> signIn([PlanSession? previous]) => run(() async {
    if (authorizing) return;
    setState(() => authorizing = true);
    try {
      final profile = await ai.plan.signIn(
        previous: previous,
        consent: previous?.signedIn == true && !previous!.mayUsePlan,
      );
      if (!mounted) return;
      if (profile.mayUsePlan) {
        await select(AiProvider.chatgpt, profile: profile);
      } else {
        inform(context, t.sf.plan_denied);
      }
    } finally {
      if (mounted) setState(() => authorizing = false);
    }
  });

  Future<void> profileMenu(PlanSession profile) async {
    if (!profile.signedIn) {
      await signIn(profile);
      return;
    }
    final value = await choose<int>(context, profile.label, {
      if (profile.mayUsePlan) 1: t.sf.choose_model,
      2: profile.mayUsePlan ? t.sf.sign_again : t.sf.plan_permissions,
      3: t.sf.sign_out,
    });
    if (!mounted) return;
    if (value == 1) await select(AiProvider.chatgpt, profile: profile);
    if (value == 2) await signIn(profile);
    if (value == 3) {
      await run(() async {
        if ((await ai.selected()).owner == profile.clientId) await ai.disable();
        final ok = await ai.plan.signOut(profile.clientId);
        if (mounted && !ok) inform(context, t.sf.sign_out_failed);
      });
    }
  }

  Future<void> keyMenu(GroqKey key) async {
    final action = await choose<int>(context, key.name, {
      1: t.sf.key_check,
      2: t.sf.key_voice,
      3: t.sf.key_chat,
      4: t.sf.remove,
    });
    if (!mounted || action == null) return;
    await run(() async {
      switch (action) {
        case 1:
          final list = await whileBusy(
            context,
            t.sf.key_check,
            () => groq.models(key: key.id),
          );
          if (list.isEmpty) throw const ServiceFailure('model');
          if (mounted) inform(context, t.sf.key_ok);
        case 2:
          await ai.keys.select(GroqPurpose.voice, key.id);
        case 3:
          await ai.keys.select(GroqPurpose.chat, key.id);
          if (mounted) await select(AiProvider.groq);
        case 4:
          if (await confirmAction(
            context,
            t.sf.remove_key,
            t.sf.remove_key_help,
            action: t.sf.remove,
            danger: true,
          )) {
            if ((await ai.selected()).owner == key.id) await ai.disable();
            await ai.keys.remove(key.id);
          }
      }
    }, key: true);
  }

  Future<void> addKey() async {
    if (await sheet<bool>(context, (_) => _AddKey(groq)) == true) refresh();
  }

  @override
  Widget build(BuildContext context) => PageFrame(
    t.sf.ai_setup,
    body: authorizing
        ? BusyBody(t.sf.sign_in_status, onStop: ai.plan.cancelSignIn)
        : FutureBuilder(
            future: view,
            builder: (ctx, snap) {
              if (snap.hasError) {
                return EmptyNotice(
                  Icons.lock_outline_rounded,
                  t.sf.attention,
                  t.sf.error,
                  action: TextButton(
                    onPressed: refresh,
                    child: Text(t.sf.retry),
                  ),
                );
              }
              if (!snap.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              final data = snap.requireData;
              final selected = data.selection;
              final onPhone = selected.provider == AiProvider.local;
              return ListView(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 30),
                children: [
                  Panel(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(t.sf.ai_provider, style: ctx.caption),
                        const SizedBox(height: 6),
                        Text(aiLabel(selected.provider), style: ctx.heading),
                        if (!onPhone) Text(selected.model, style: ctx.caption),
                        const SizedBox(height: 10),
                        Text(onPhone ? t.sf.offline_help : t.sf.provider_info),
                        if (!onPhone)
                          TextButton(
                            onPressed: () => run(ai.disable),
                            child: Text(t.sf.only_device),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 22),
                  SectionTitle(
                    t.sf.plan_only,
                    action: t.sf.usage,
                    onTap: () => manageUsage(context),
                  ),
                  const SizedBox(height: 6),
                  Panel(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(t.sf.plan_label, style: ctx.caption),
                        for (final profile in data.accounts)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            key: ValueKey(profile.clientId),
                            onTap: () => profileMenu(profile),
                            title: Text(
                              profile.label,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              !profile.signedIn
                                  ? t.sf.sign_again
                                  : profile.mayUsePlan
                                  ? t.sf.choose_model
                                  : t.sf.plan_denied,
                            ),
                            trailing: Icon(
                              profile.clientId == selected.owner
                                  ? Icons.check_circle_rounded
                                  : Icons.chevron_right_rounded,
                            ),
                          ),
                        const SizedBox(height: 16),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: ctx.night
                                ? Colors.white
                                : Colors.black,
                            foregroundColor: ctx.night
                                ? Colors.black
                                : Colors.white,
                            minimumSize: const Size(0, 48),
                          ),
                          onPressed: () => signIn(),
                          child: Text(t.sf.chat_sign_in),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 22),
                  SectionTitle(t.sf.groq_keys),
                  const SizedBox(height: 10),
                  Panel(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(t.sf.key_help, style: ctx.caption),
                        const SizedBox(height: 8),
                        for (final key in data.keys)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            onTap: () => keyMenu(key),
                            title: Text(key.name, maxLines: 2),
                            subtitle: Text(
                              [
                                '•••• ${key.hint}',
                                if (key.id == data.voice) t.sf.voice,
                                if (key.id == data.chat) t.sf.chat,
                              ].join(' · '),
                            ),
                            trailing: const Icon(Icons.more_vert_rounded),
                          ),
                        FilledButton.tonalIcon(
                          onPressed: addKey,
                          icon: const Icon(Icons.key_rounded),
                          label: Text(t.sf.add_key),
                        ),
                      ],
                    ),
                  ),
                  if (data.keys.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Panel(
                      padding: EdgeInsets.zero,
                      child: Column(
                        children: [
                          if (data.chat != null)
                            SettingRow(
                              Icons.bubble_chart_outlined,
                              t.sf.choose_model,
                              () => select(AiProvider.groq),
                              detail: 'Groq',
                            ),
                          if (data.voice != null)
                            SettingRow(
                              Icons.graphic_eq_rounded,
                              t.sf.voice_model,
                              () => run(() async {
                                final live = await whileBusy(
                                  context,
                                  t.sf.choose_model,
                                  () => groq.models(purpose: GroqPurpose.voice),
                                );
                                if (!context.mounted) return;
                                final supported = {
                                  for (final id in whisperModels)
                                    if (live.contains(id)) id: id,
                                };
                                if (supported.isEmpty) {
                                  throw const ServiceFailure('model');
                                }
                                final id = await choose<String>(
                                  context,
                                  t.sf.voice_model,
                                  supported,
                                  selected: data.whisper,
                                );
                                if (id != null) await ai.setWhisper(id);
                              }, key: true),
                              detail: data.whisper,
                            ),
                        ],
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
  );
}

class _AddKey extends StatefulWidget {
  const _AddKey(this.api);
  final GroqApi api;
  @override
  State<_AddKey> createState() => _AddKeyState();
}

class _AddKeyState extends State<_AddKey> {
  final name = TextEditingController(), secret = TextEditingController();
  String? error;
  bool checking = false;
  @override
  void dispose() {
    name.dispose();
    secret.dispose();
    super.dispose();
  }

  Future<void> check() async {
    if (checking) return;
    if (name.text.trim().isEmpty) {
      setState(() => error = t.sf.key_name);
      return;
    }
    setState(() {
      checking = true;
      error = null;
    });
    try {
      final key = secret.text.trim();
      final label = name.text.trim();
      GroqKeys.validate(key);
      final list = await widget.api.models(value: key);
      if (list.isEmpty) throw const ServiceFailure('model');
      if (!mounted) return;
      await widget.api.keys.add(label, key);
      if (mounted) {
        secret.clear();
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) setState(() => error = aiReason(e, groq: true));
    } finally {
      if (mounted) setState(() => checking = false);
    }
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(t.sf.add_key, style: context.heading),
        const SizedBox(height: 12),
        TextField(
          controller: name,
          enabled: !checking,
          decoration: fieldDecoration(
            context,
            t.sf.key_name,
          ).copyWith(counterText: ''),
          maxLength: 60,
        ),
        const SizedBox(height: 10),
        TextField(
          controller: secret,
          enabled: !checking,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          autofillHints: null,
          keyboardType: TextInputType.visiblePassword,
          decoration: fieldDecoration(
            context,
            t.sf.key_secret,
            icon: Icons.lock_outline,
          ),
        ),
        const SizedBox(height: 12),
        if (error != null)
          Text(error!, style: TextStyle(color: context.tones.error)),
        FilledButton(
          onPressed: checking ? null : check,
          child: Text(checking ? t.sf.key_check : t.sf.check_save),
        ),
      ],
    ),
  );
}

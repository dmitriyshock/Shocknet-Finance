import 'dart:async';
import 'dart:convert';

import 'package:monekin/core/database/services/shocknight/assistant_tools.dart';
import 'package:monekin/core/database/services/shocknight/chat_filters.dart';
import 'package:monekin/core/database/services/shocknight/chat_service.dart';
import 'package:monekin/core/database/services/user-setting/private_mode_service.dart';
import 'package:monekin/core/services/shocknight/model_request.dart';
import 'package:monekin/core/services/shocknight/network.dart';

import 'ai_settings.dart';
import 'answer_card.dart';
import 'components.dart';
import 'entry_editor.dart';
import 'import_preview.dart';

class ChatPanel extends StatefulWidget {
  const ChatPanel(this.db, {super.key, this.access, this.makeRequest});
  final AppDB db;
  final AiAccess? access;
  final ModelRequest Function(AiAccess)? makeRequest;
  @override
  State<ChatPanel> createState() => _ChatPanelState();
}

class _ChatPanelState extends State<ChatPanel> {
  late final ai = widget.access ?? AiAccess.device;
  late final history = ChatHistory(widget.db);
  late final service = ChatService(widget.db);
  final input = TextEditingController(), scroll = ScrollController();
  List<SfMessage> messages = [];
  ModelSelection selected = localModel;
  String? thread, latest, failed, lastPrompt, notice;
  String live = '';
  ModelRequest? active;
  ToolAnswer? answer;
  ReportWindow period = ReportWindow.forDate(DateTime.now());
  bool loading = true;
  bool get busy => active != null;
  @override
  void initState() {
    super.initState();
    unawaited(load());
  }

  @override
  void dispose() {
    active?.cancel();
    scroll.dispose();
    input.dispose();
    super.dispose();
  }

  Future<void> load() async {
    try {
      final recent = await history.list();
      if (!mounted) return;
      await switchThread(recent.firstOrNull?.id);
      await readProvider();
    } catch (_) {
      if (mounted) {
        setState(() {
          notice = t.sf.error;
          loading = false;
        });
      }
    }
  }

  Future<void> readProvider() async {
    try {
      final choice = await ai.selected();
      if (mounted) setState(() => selected = choice);
    } catch (_) {
      if (mounted) setState(() => selected = localModel);
    }
  }

  Future<void> switchThread(String? key) async {
    if (busy) return;
    setState(() {
      loading = true;
    });
    final rows = key == null ? <SfMessage>[] : await history.read(key);
    if (!mounted) return;
    setState(() {
      latest = failed = lastPrompt = notice = null;
      thread = key;
      messages = rows;
      answer = null;
      input.clear();
      loading = false;
    });
    end();
  }

  Future<void> reload() async {
    final rows = await history.read(thread!);
    if (!mounted) return;
    setState(() => messages = rows);
    end();
  }

  void end() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && scroll.hasClients) scroll.jumpTo(0);
    });
  }

  ModelRequest begin() {
    final req = widget.makeRequest?.call(ai) ?? ModelRequest(ai);
    setState(() {
      active = req;
      live = '';
      failed = null;
      notice = null;
    });
    end();
    return req;
  }

  void finish(ModelRequest req) {
    req.close();
    if (mounted && active == req) {
      setState(() {
        active = null;
        live = '';
      });
    }
  }

  void failure(Object error, ModelRequest req, String question) {
    if (!mounted || active != req) return;
    setState(() {
      failed = question;
      notice = req.cancelled
          ? t.sf.cancelled
          : (error is ServiceFailure && error.code == 'tool')
          ? t.sf.tool_error
          : aiReason(error, groq: selected.provider == AiProvider.groq);
    });
    end();
  }

  Future<void> send(
    String value, {
    bool offline = false,
    SfMessage? retry,
  }) async {
    if (busy || loading || value.trim().isEmpty) return;
    final q = value.trim();
    final previous = retry == null ? lastReport(messages) : null;
    final repeat = retry == null ? null : decodeFilters(retry.data);
    final req = begin();
    FocusScope.of(context).unfocus();
    input.clear();
    try {
      final info = await history.ask(thread, q);
      if (!mounted) return;
      thread = info.thread;
      latest = null;
      answer = null;
      lastPrompt = q;
      await reload();
      req.check();
      final response = await service.calculate(
        q,
        period,
        selected: offline ? localModel : selected,
        request: req,
        previous: previous,
        repeat: repeat,
      );
      req.check();
      if (!mounted) return;
      final id = await history.reply(
        thread!,
        answerText(response, q),
        rows: response.rows,
        filters: response.change ? null : response.intent,
      );
      if (!mounted) return;
      latest = id;
      answer = response;
      await reload();
    } catch (error) {
      failure(error, req, q);
    } finally {
      finish(req);
    }
  }

  Future<void> explain() async {
    final a = answer;
    final q = lastPrompt;
    if (busy ||
        a == null ||
        q == null ||
        !a.interpretable ||
        selected.provider == AiProvider.local) {
      return;
    }
    final prefs = await service.instructions();
    if (!mounted) return;
    final confirmed = await sheet<bool>(
      context,
      (ctx) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(19, 2, 19, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(t.sf.share_aggregate, style: ctx.heading),
            Text(
              '${aiLabel(selected.provider)} · ${selected.model}',
              style: ctx.caption,
            ),
            const SizedBox(height: 12),
            Text(t.sf.aggregate_help),
            const SizedBox(height: 12),
            Text(q, style: ctx.subhead),
            if (prefs.isNotEmpty) Text(prefs),
            const SizedBox(height: 10),
            SelectableText(
              const JsonEncoder.withIndent('  ').convert(a.aggregate()),
              style: ctx.caption.copyWith(fontFamily: 'monospace'),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(t.sf.use_model),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(t.sf.cancel),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    final req = begin();
    try {
      final content = await service.interpret(
        q,
        a,
        selected: selected,
        request: req,
        reviewedInstructions: prefs,
        delta: (v) {
          if (!mounted || req.cancelled) return;
          setState(() => live += v);
        },
      );
      if (!mounted || req.cancelled) return;
      await history.reply(thread!, '${t.sf.ai_disclaimer}\n\n$content');
      await reload();
    } catch (error) {
      failure(error, req, q);
    } finally {
      finish(req);
    }
  }

  Future<void> review() async {
    final a = answer;
    if (a == null || busy) return;
    try {
      final ok = await previewDrafts(
        context,
        widget.db,
        a.drafts,
        warning: a.partial ? t.sf.speech_partial : null,
        title: t.sf.assistant,
      );
      if (!mounted || !ok) return;
      setState(() {
        answer = null;
      });
      await history.reply(thread!, t.sf.saved);
      await reload();
    } catch (e) {
      if (mounted) inform(context, reasonFor(e));
    }
  }

  Future<void> showHistory() async {
    try {
      final data = await history.list();
      if (!mounted) return;
      final choice = await sheet<({String? id, bool remove})>(
        context,
        (ctx) => ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: 18),
          children: [
            SettingRow(
              Icons.add_comment_outlined,
              t.sf.new_chat,
              () => Navigator.pop(ctx, (id: null, remove: false)),
            ),
            for (final item in data)
              ListTile(
                title: Text(
                  item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  dateLabel(DateTime.parse(item.updated), time: true),
                ),
                selected: item.id == thread,
                leading: const Icon(Icons.chat_bubble_outline_rounded),
                onTap: () => Navigator.pop(ctx, (id: item.id, remove: false)),
                trailing: IconButton(
                  tooltip: t.sf.remove,
                  onPressed: () =>
                      Navigator.pop(ctx, (id: item.id, remove: true)),
                  icon: const Icon(Icons.delete_outline_rounded),
                ),
              ),
          ],
        ),
      );
      if (!mounted || choice == null) return;
      if (choice.remove) {
        if (!await confirmAction(
          context,
          t.sf.delete_thread,
          t.sf.delete_thread_hint,
          action: t.sf.remove,
          danger: true,
        )) {
          return;
        }
        await history.delete(choice.id!);
        if (mounted && choice.id == thread) await switchThread(null);
      } else {
        await switchThread(choice.id);
      }
    } catch (e) {
      if (mounted) inform(context, reasonFor(e));
    }
  }

  Future<void> options() async {
    final choice = await choose<int>(context, t.sf.assistant, {
      0: t.sf.new_chat,
      1: t.sf.ai_setup,
      2: t.sf.edit_memory,
      3: t.sf.period,
    });
    if (!mounted || choice == null) return;
    if (choice == 0) {
      await switchThread(null);
      return;
    }
    if (choice == 1) {
      await settings();
      return;
    }
    if (choice == 3) {
      await chooseDates();
      return;
    }
    final prefs = await service.instructions();
    bool exclude = await widget.db.option(ChatService.omitKey) == '1';
    if (!mounted) return;
    var updated = prefs;
    final ok = await sheet<bool>(
      context,
      (ctx) => StatefulBuilder(
        builder: (ctx, rebuild) => SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(t.sf.edit_memory, style: ctx.heading),
              const SizedBox(height: 14),
              TextFormField(
                initialValue: prefs,
                onChanged: (v) => updated = v,
                enableIMEPersonalizedLearning: false,
                minLines: 3,
                maxLines: 7,
                maxLength: 1200,
                decoration: fieldDecoration(ctx, t.sf.ai_instructions),
              ),
              Text(t.sf.preferences_help, style: ctx.caption),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: exclude,
                onChanged: (v) => rebuild(() => exclude = v),
                title: Text(t.sf.omit_special),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(t.sf.save),
              ),
            ],
          ),
        ),
      ),
    );
    if (ok == true) await service.remember(updated, exclude);
  }

  Future<void> settings() async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => AiSettingsPage(access: ai)));
    await readProvider();
  }

  Future<void> chooseDates() async {
    final w = await choosePeriod(context, period);
    if (mounted && w != null) setState(() => period = w);
  }

  Widget welcome(BuildContext ctx) => ListView(
    padding: const EdgeInsets.fromLTRB(17, 12, 17, 14),
    children: [
      Panel(
        color: Palette.navy,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(
              Icons.auto_awesome_rounded,
              color: Palette.mint,
              size: 32,
            ),
            const SizedBox(height: 20),
            Text(
              t.sf.starter,
              style: ctx.heading.copyWith(color: Colors.white, fontSize: 23),
            ),
            const SizedBox(height: 8),
            Text(
              selected.provider == AiProvider.local
                  ? t.sf.local_answers
                  : t.sf.ai_answers,
              style: ctx.caption.copyWith(
                color: const Color(0xffd3dff7),
                fontSize: 14.5,
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      for (final entry in {
        t.sf.ask_overview: Icons.donut_large_rounded,
        t.sf.ask_compare: Icons.bar_chart_rounded,
        t.sf.ask_product: Icons.shopping_bag_outlined,
        t.sf.ask_savings: Icons.savings_outlined,
        t.sf.ask_recurring: Icons.repeat_rounded,
        t.sf.ask_sample: Icons.add_circle_outline,
      }.entries)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Panel(
            padding: EdgeInsets.zero,
            child: SettingRow(entry.value, entry.key, () {
              input.text = entry.key;
              input.selection = TextSelection.collapsed(
                offset: input.text.length,
              );
            }, trailing: const Icon(Icons.north_west_rounded, size: 17)),
          ),
        ),
    ],
  );

  Widget conversation(BuildContext ctx) => ListView.builder(
    controller: scroll,
    reverse: true,
    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
    padding: const EdgeInsets.fromLTRB(16, 6, 16, 5),
    itemCount: messages.length,
    itemBuilder: (ctx, index) {
      final pos = messages.length - index - 1;
      final m = messages[pos];
      final can = !busy && m.id == latest && answer != null;
      final question = pos > 0 && messages[pos - 1].role == 'user'
          ? messages[pos - 1].content
          : null;
      return AnswerCard(
        widget.db,
        m,
        key: ValueKey(m.id),
        provider: question != null ? t.sf.local_result : null,
        retry: !busy && question != null
            ? () => send(question, retry: m)
            : null,
        review: can && answer!.drafts.isNotEmpty ? review : null,
        explain:
            can &&
                selected.provider != AiProvider.local &&
                answer!.interpretable
            ? explain
            : null,
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    // Money can appear anywhere in a user question or a streamed answer.
    // Replace the view, including its semantics and sharing controls. Keep the
    // selected thread and unsent question in this state until it is visible.
    final privacy = PrivateModeService.instance;
    return StreamBuilder<bool>(
      stream: privacy.privateModeStream,
      initialData: privacy.hidden,
      builder: (ctx, state) {
        if (state.data == true || privacy.hidden) {
          return Center(
            child: SingleChildScrollView(
              child: EmptyNotice(
                Icons.visibility_off_outlined,
                t.sf.hidden_chat,
                t.sf.hidden_chat_info,
                action: FilledButton.tonalIcon(
                  onPressed: () => privacy.setPrivateMode(false),
                  icon: const Icon(Icons.visibility_outlined),
                  label: Text(t.sf.private_off),
                ),
              ),
            ),
          );
        }
        return _conversationView(ctx);
      },
    );
  }

  Widget _conversationView(BuildContext context) {
    final local = selected.provider == AiProvider.local;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(17, 4, 8, 2),
          child: Row(
            children: [
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(t.sf.chat, style: context.heading),
                ),
              ),
              IconButton(
                tooltip: t.sf.conversations,
                onPressed: busy || loading ? null : showHistory,
                icon: const Icon(Icons.history_rounded),
              ),
              IconButton(
                tooltip: t.sf.settings,
                onPressed: busy || loading ? null : options,
                icon: const Icon(Icons.more_horiz_rounded),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(
            children: [
              Expanded(
                child: TextButton.icon(
                  icon: Icon(
                    local
                        ? Icons.phone_android_rounded
                        : Icons.auto_awesome_outlined,
                    size: 16,
                  ),
                  label: Text(
                    aiLabel(selected.provider),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onPressed: busy ? null : settings,
                ),
              ),
              Expanded(
                child: TextButton.icon(
                  icon: const Icon(Icons.calendar_today_outlined, size: 15),
                  label: Text(
                    periodLabel(period),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onPressed: busy ? null : chooseDates,
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: loading
              ? const Center(child: CircularProgressIndicator())
              : messages.isEmpty
              ? welcome(context)
              : conversation(context),
        ),
        if (notice != null || busy)
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .21,
            ),
            child: SingleChildScrollView(
              reverse: true,
              padding: const EdgeInsets.fromLTRB(18, 4, 18, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (busy) const LinearProgressIndicator(),
                  Text(
                    notice ?? (live.isEmpty ? t.sf.composing : live),
                    style: context.caption,
                  ),
                  if (failed != null)
                    Wrap(
                      children: [
                        TextButton(
                          onPressed: () => send(failed!),
                          child: Text(t.sf.retry),
                        ),
                        if (!local)
                          TextButton(
                            onPressed: () => send(failed!, offline: true),
                            child: Text(t.sf.use_local),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 5, 12, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: input,
                  minLines: 1,
                  maxLines: 3,
                  maxLength: 4000,
                  textCapitalization: TextCapitalization.sentences,
                  enableIMEPersonalizedLearning: false,
                  decoration: InputDecoration(
                    counterText: '',
                    hintText: t.sf.ask,
                    filled: true,
                    fillColor: context.panelColor,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 17,
                      vertical: 13,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(26),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ValueListenableBuilder(
                valueListenable: input,
                builder: (ctx, value, _) => IconButton.filled(
                  tooltip: busy ? t.sf.stop : t.sf.send,
                  onPressed: busy
                      ? () => active?.cancel()
                      : loading || value.text.trim().isEmpty
                      ? null
                      : () => send(value.text),
                  style: IconButton.styleFrom(fixedSize: const Size(48, 48)),
                  icon: Icon(
                    busy ? Icons.stop_rounded : Icons.arrow_upward_rounded,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

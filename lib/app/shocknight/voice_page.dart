import 'dart:async';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:monekin/core/services/shocknight/device_dictation.dart';
import 'package:monekin/core/services/shocknight/documents.dart';
import 'package:monekin/core/services/shocknight/groq.dart';
import 'package:monekin/core/services/shocknight/model_request.dart';
import 'package:monekin/core/services/shocknight/voice_parser.dart';

import 'ai_settings.dart';
import 'cloud_ui.dart';
import 'components.dart';
import 'entry_editor.dart';
import 'import_preview.dart';

class VoicePage extends StatefulWidget {
  const VoicePage(
    this.db, {
    super.key,
    this.initial,
    this.clientFactory,
    this.access,
    this.documents = const DeviceDocuments(),
    this.dictation = const DeviceDictation(),
  });
  final AppDB db;
  final http.Client Function()? clientFactory;
  final DocumentInput? initial;
  final AiAccess? access;
  final DeviceDocuments documents;
  final DeviceDictation dictation;
  @override
  State<VoicePage> createState() => _VoicePageState();
}

class _VoicePageState extends State<VoicePage> with WidgetsBindingObserver {
  late final ai = widget.access ?? AiAccess.device;
  final transcript = TextEditingController();
  Timer? timer;
  int duration = 0;
  bool recording = false, busy = false, starting = false;
  bool canDictate = false, dictating = false;
  http.Client? client;
  String? warning;
  int generation = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_checkAvailability());
    if (widget.initial != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(transcribe(widget.initial!));
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    generation++;
    timer?.cancel();
    if (recording || starting) {
      unawaited(widget.documents.cancelRecording().catchError((_) {}));
    }
    if (dictating) unawaited(widget.dictation.cancel());
    client?.close();
    transcript.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.paused &&
        state != AppLifecycleState.hidden) {
      return;
    }
    if (recording || starting) unawaited(discard());
    if (dictating) _cancelDictation();
  }

  Future<void> _checkAvailability() async {
    final available = await widget.dictation.available();
    if (mounted && available) setState(() => canDictate = true);
  }

  void _cancelDictation() {
    generation++;
    setState(() => dictating = false);
    unawaited(widget.dictation.cancel());
  }

  Future<void> _dictate() async {
    if (busy || starting || recording || dictating || !canDictate) return;
    final attempt = ++generation;
    FocusScope.of(context).unfocus();
    setState(() {
      warning = null;
      dictating = true;
    });
    try {
      final result = await widget.dictation.listen();
      if (!mounted || generation != attempt || result == null) return;
      _appendTranscript(result);
    } catch (error) {
      if (!mounted || generation != attempt) return;
      final code = error is PlatformException ? error.code : null;
      warning = switch (code) {
        'language' => t.sf.device_missing,
        'microphone' => t.sf.microphone,
        'timeout' || 'no_match' => t.sf.audio_missing,
        _ => t.sf.device_unavailable,
      };
    } finally {
      if (mounted && generation == attempt) setState(() => dictating = false);
    }
  }

  void _appendTranscript(String result) {
    final before = transcript.text.trimRight();
    final text = before.isEmpty ? result : '$before\n$result';
    if (text.length > 12000) {
      warning = t.sf.device_long;
    } else {
      transcript.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
    }
  }

  Future<void> settings() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => AiSettingsPage(access: ai)),
    );
  }

  Future<bool> ready() async {
    if (await ai.keys.selected(GroqPurpose.voice) != null) return true;
    if (!mounted) return false;
    final ok = await confirmAction(
      context,
      t.sf.voice_input,
      t.sf.key_needed,
      action: t.sf.configure,
    );
    if (!ok || !mounted) return false;
    await settings();
    return mounted && await ai.keys.selected(GroqPurpose.voice) != null;
  }

  void failure(Object error) {
    if (mounted) {
      setState(() {
        recording = false;
        busy = false;
        warning = aiReason(error, groq: true);
      });
    }
  }

  Future<void> start() async {
    if (recording || busy || dictating || starting) return;
    final attempt = ++generation;
    starting = true;
    try {
      if (!await ready() || !mounted || attempt != generation) return;
      setState(() {
        busy = true;
        warning = null;
      });
      await widget.documents.startRecording();
      if (!mounted || generation != attempt) return;
      setState(() {
        busy = false;
        recording = true;
        duration = 0;
      });
      timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted || !recording) return;
        setState(() => duration++);
        if (duration >= 180) unawaited(finish());
      });
    } catch (error) {
      if (attempt == generation) failure(error);
    } finally {
      if (attempt == generation) starting = false;
    }
  }

  Future<void> discard() async {
    final attempt = ++generation;
    timer?.cancel();
    if (mounted) {
      setState(() {
        starting = false;
        recording = false;
        busy = false;
      });
    }
    try {
      await widget.documents.cancelRecording();
    } catch (e) {
      if (attempt == generation) failure(e);
    }
  }

  Future<void> finish() async {
    if (!recording) return;
    timer?.cancel();
    setState(() {
      recording = false;
      busy = true;
    });
    try {
      final file = await widget.documents.stopRecording();
      if (!mounted) return;
      setState(() => busy = false);
      if (file != null) await transcribe(file);
    } catch (e) {
      failure(e);
    }
  }

  Future<void> open() async {
    try {
      final file = await widget.documents.open('audio');
      if (file != null && mounted) await transcribe(file);
    } catch (e) {
      failure(e);
    }
  }

  Future<void> transcribe(DocumentInput file) async {
    final attempt = ++generation;
    try {
      if (file.kind != DocumentKind.audio) {
        setState(() => warning = t.sf.audio_missing);
        return;
      }
      if (!await ready() || !mounted) return;
      final model = await ai.whisper();
      if (!mounted ||
          !await confirmAction(
            context,
            t.sf.audio_consent,
            '${t.sf.audio_privacy}\n\n$model',
            action: t.sf.send,
          ) ||
          !mounted) {
        return;
      }
      setState(() {
        warning = null;
        busy = true;
      });
      final connection = client = widget.clientFactory?.call() ?? http.Client();
      try {
        final result = await GroqApi(
          ai.keys,
          connection,
        ).transcribe(file, model: model);
        if (mounted && attempt == generation) {
          _appendTranscript(result);
          setState(() => busy = false);
        }
      } finally {
        connection.close();
        if (client == connection) client = null;
      }
    } catch (e) {
      if (attempt == generation) failure(e);
    }
  }

  Future<void> parse() async {
    try {
      final accounts = await widget.db.rows(
        "SELECT id,name FROM accounts WHERE currencyId='RUB' AND type='money' AND closingDate IS NULL ORDER BY displayOrder",
      );
      if (!mounted) return;
      final result = VoiceParser(
        accounts: {
          for (final a in accounts)
            a.read<String>('id'): a.read<String>('name'),
        },
      ).parse(transcript.text);
      if (result.drafts.isEmpty) {
        setState(() => warning = t.sf.speech_no_money);
        return;
      }
      final missing = result.unresolved;
      final saved = await previewDrafts(
        context,
        widget.db,
        result.drafts,
        title: t.sf.voice_input,
        warning: missing.isEmpty
            ? null
            : '${t.sf.speech_partial}\n${missing.take(5).join('\n')}',
      );
      if (saved && mounted) Navigator.maybePop(context);
    } catch (e) {
      failure(e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final remaining =
        '${(duration ~/ 60).toString().padLeft(2, '0')}:${(duration % 60).toString().padLeft(2, '0')}';
    return PageFrame(
      t.sf.voice_input,
      actions: [
        IconButton(
          tooltip: t.sf.ai_setup,
          onPressed: recording || busy || dictating ? null : settings,
          icon: const Icon(Icons.tune_rounded),
        ),
      ],
      body: dictating
          ? BusyBody(
              t.sf.device_listening,
              detail: t.sf.device_pause,
              onStop: _cancelDictation,
            )
          : busy
          ? BusyBody(
              t.sf.speech_work,
              onStop: client == null
                  ? null
                  : () {
                      generation++;
                      client?.close();
                      setState(() => busy = false);
                    },
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(17, 8, 17, 28),
              children: [
                Panel(
                  color: Palette.navy,
                  child: Column(
                    children: [
                      const SizedBox(height: 8),
                      Text(
                        recording ? remaining : t.sf.speech_header,
                        style: context.subhead.copyWith(
                          color: Colors.white,
                          fontSize: recording ? 32 : 20,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 18),
                      Semantics(
                        container: true,
                        button: true,
                        label: recording ? t.sf.stop : t.sf.record,
                        child: Material(
                          shape: const CircleBorder(),
                          color: recording
                              ? const Color(0xffffb3ac)
                              : Palette.mint,
                          child: InkWell(
                            customBorder: const CircleBorder(),
                            onTap: recording ? finish : start,
                            child: SizedBox.square(
                              dimension: 86,
                              child: Icon(
                                recording
                                    ? Icons.stop_rounded
                                    : Icons.mic_none_rounded,
                                color: Palette.navy,
                                size: 38,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 11),
                      ExcludeSemantics(
                        excluding: !recording,
                        child: Text(
                          recording ? t.sf.speech_listening : t.sf.record,
                          style: context.subhead.copyWith(color: Colors.white),
                        ),
                      ),
                      const SizedBox(height: 10),
                      if (!recording)
                        Text(
                          canDictate ? t.sf.groq_record_hint : t.sf.audio_limit,
                          textAlign: TextAlign.center,
                          style: context.caption.copyWith(
                            color: const Color(0xffcedbf0),
                          ),
                        ),
                      if (recording)
                        TextButton(
                          onPressed: discard,
                          child: Text(
                            t.sf.cancel,
                            style: const TextStyle(color: Palette.mint),
                          ),
                        ),
                    ],
                  ),
                ),
                if (!recording) ...[
                  const SizedBox(height: 8),
                  if (canDictate)
                    OutlinedButton.icon(
                      onPressed: _dictate,
                      icon: const Icon(Icons.settings_voice_outlined),
                      label: Text(
                        t.sf.device_voice,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  if (warning != null)
                    Semantics(
                      liveRegion: true,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text(
                          warning!,
                          style: context.caption.copyWith(
                            color: context.tones.error,
                          ),
                        ),
                      ),
                    ),
                  TextButton.icon(
                    onPressed: open,
                    icon: const Icon(Icons.audio_file_outlined),
                    label: Text(t.sf.audio_file),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: transcript,
                    minLines: 4,
                    maxLines: 9,
                    maxLength: 12000,
                    onChanged: (_) => setState(() => warning = null),
                    textCapitalization: TextCapitalization.sentences,
                    enableIMEPersonalizedLearning: false,
                    decoration: fieldDecoration(context, t.sf.speech_result)
                        .copyWith(
                          counterText: '',
                          hintText: t.sf.speech_hint,
                          hintMaxLines: 7,
                          alignLabelWithHint: true,
                          floatingLabelBehavior: FloatingLabelBehavior.always,
                        ),
                  ),
                  const SizedBox(height: 10),
                  Text(t.sf.speech_manual, style: context.caption),
                ],
              ],
            ),
      bottom: recording || busy || dictating
          ? null
          : FilledButton(
              onPressed: transcript.text.trim().isEmpty ? null : parse,
              child: Text(t.sf.speech_parse),
            ),
    );
  }
}

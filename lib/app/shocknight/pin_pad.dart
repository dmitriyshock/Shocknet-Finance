import 'dart:async';

import 'package:monekin/core/services/shocknight/pin_lock.dart';

import 'components.dart';

/// The gate is above the Navigator. This keypad needs neither a text editing
/// overlay nor a system keyboard, clipboard, autofill or prediction service.
class PinPad extends StatefulWidget {
  const PinPad({
    super.key,
    required this.onSuccess,
    this.create = false,
    this.store,
  });
  final PinLock? store;
  final bool create;
  final ValueChanged<String> onSuccess;

  @override
  State<PinPad> createState() => _PinPadState();
}

class _PinPadState extends State<PinPad> with WidgetsBindingObserver {
  String code = '';
  String? first;
  String? error;
  int remaining = 0;
  bool busy = false;
  int generation = 0;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Never submit an old success after a trip through the background.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      setState(() {
        generation++;
        code = '';
        first = null;
        error = null;
      });
    }
  }

  void pause(int seconds) {
    timer?.cancel();
    remaining = seconds;
    if (seconds > 0) {
      timer = Timer.periodic(const Duration(seconds: 1), (timer) {
        setState(() => remaining--);
        if (remaining <= 0) timer.cancel();
      });
    }
  }

  Future<void> digit(int value) async {
    if (busy || remaining > 0) return;
    setState(() {
      error = null;
      if (value < 0) {
        if (code.isNotEmpty) {
          code = code.substring(0, code.length - 1);
        } else {
          first = null;
        }
      } else if (code.length < 6) {
        code += '$value';
      }
    });
    if (code.length != 6) return;
    if (widget.create) {
      if (first == code) {
        widget.onSuccess(code);
        return;
      }
      setState(() {
        if (first != null) {
          error = t.sf.pin_mismatch;
          first = null;
        } else {
          first = code;
        }
        code = '';
      });
      return;
    }
    final turn = generation;
    setState(() => busy = true);
    try {
      final result = await (widget.store ?? PinLock.device).verify(code);
      if (!mounted || generation != turn) return;
      if (result.accepted) {
        widget.onSuccess(code);
      } else {
        setState(() {
          pause(result.waitSeconds);
          if (remaining == 0) error = t.sf.pin_bad;
        });
      }
    } catch (_) {
      if (mounted && generation == turn) setState(() => error = t.sf.pin_error);
    } finally {
      if (mounted) {
        setState(() {
          code = '';
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = t.sf;
    final disabled = busy || remaining > 0;
    Widget key(int value) => Expanded(
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: SizedBox(
          height: 56,
          child: value == -2
              ? null
              : TextButton(
                  key: ValueKey('pin-$value'),
                  onPressed: disabled ? null : () => digit(value),
                  style: TextButton.styleFrom(
                    foregroundColor: context.tones.onSurface,
                    backgroundColor: context.tones.surfaceContainerHigh,
                    padding: EdgeInsets.zero,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(20),
                    ),
                  ),
                  child: value < 0
                      ? Icon(
                          Icons.backspace_outlined,
                          semanticLabel: MaterialLocalizations.of(context)
                              .deleteButtonTooltip,
                        )
                      : Text(
                          '$value',
                          style: const TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                ),
        ),
      ),
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 310),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            widget.create
                ? (first == null ? s.pin_new : s.pin_confirm)
                : s.pin_enter,
            style: context.subhead,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 18),
          Semantics(
            label: '${code.length} / 6',
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (int i = 0; i < 6; i++)
                  Container(
                    width: 15,
                    height: 15,
                    margin: const EdgeInsets.symmetric(horizontal: 6),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        width: 1.6,
                        color: context.tones.primary,
                      ),
                      color: code.length > i ? context.tones.primary : null,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 30),
            child: busy
                ? const SizedBox.square(
                    dimension: 20,
                    child: Center(
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                : Semantics(
                    liveRegion: true,
                    child: Text(
                      remaining > 0
                          ? s.pin_wait(seconds: remaining)
                          : error ?? '',
                      textAlign: TextAlign.center,
                      style: context.caption.copyWith(
                        color: context.tones.error,
                      ),
                    ),
                  ),
          ),
          for (final row in const [
            [1, 2, 3],
            [4, 5, 6],
            [7, 8, 9],
            [-2, 0, -1],
          ])
            Row(children: [for (final n in row) key(n)]),
        ],
      ),
    );
  }
}

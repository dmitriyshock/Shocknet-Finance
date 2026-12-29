// Disposable AOSP emulator entry point. This file is not imported by the app.
// Only the recording bridge is exercised. No credentials or network clients.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:monekin/core/services/shocknight/documents.dart';

void main() {
  if (!kDebugMode || !const bool.fromEnvironment('SHOCKNET_RECORDER_PROBE')) {
    return;
  }
  runApp(const _RecorderProbe());
}

class _RecorderProbe extends StatefulWidget {
  const _RecorderProbe();

  @override
  State<_RecorderProbe> createState() => _RecorderProbeState();
}

class _RecorderProbeState extends State<_RecorderProbe> {
  static const documents = DeviceDocuments();
  String status = 'PROBE_READY';
  bool working = false;

  // Verify container structure without logging or retaining any audio bytes.
  bool hasAtom(Uint8List data, String atom) {
    final codes = atom.codeUnits;
    for (var i = 0; i + 4 <= data.length; i++) {
      if (data[i] == codes[0] &&
          data[i + 1] == codes[1] &&
          data[i + 2] == codes[2] &&
          data[i + 3] == codes[3]) {
        return true;
      }
    }
    return false;
  }

  Future<String> next() async {
    switch (status) {
      case 'PROBE_READY':
        try {
          await documents.startRecording();
          return 'PROBE_RECORDING';
        } on PlatformException catch (error) {
          if (error.code == 'microphone') return 'PROBE_DENIED';
          rethrow;
        }
      case 'PROBE_RECORDING':
        final file = await documents.stopRecording();
        if (file == null ||
            file.audioExtension != 'm4a' ||
            file.kind != DocumentKind.audio ||
            file.type != 'audio/mp4' ||
            file.bytes.length < 512 ||
            ![
              'ftyp',
              'mdat',
              'moov',
              'mp4a',
            ].every((atom) => hasAtom(file.bytes, atom))) {
          return 'PROBE_FORMAT_ERROR';
        }
        return 'PROBE_VALID_M4A';
      case 'PROBE_VALID_M4A':
        await documents.startRecording();
        return 'PROBE_DISCARD';
      case 'PROBE_DISCARD':
        await documents.cancelRecording();
        return 'PROBE_CANCELLED';
      case 'PROBE_CANCELLED':
        await documents.startRecording();
        return 'PROBE_BACKGROUND';
      default:
        return status;
    }
  }

  Future<void> advance() async {
    if (working) return;
    working = true;
    try {
      final result = await next();
      if (mounted) setState(() => status = result);
    } catch (_) {
      if (mounted) setState(() => status = 'PROBE_NATIVE_ERROR');
    } finally {
      working = false;
    }
  }

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.ltr,
    child: Center(
      child: GestureDetector(
        onTap: advance,
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            status,
            style: const TextStyle(fontSize: 16, color: Color(0xff125a44)),
          ),
        ),
      ),
    ),
  );
}

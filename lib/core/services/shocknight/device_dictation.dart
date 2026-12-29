import 'dart:async';

import 'package:flutter/services.dart';

import 'receipt_parser.dart';

/// The native implementation uses Android's on-device recognizer exclusively.
/// A missing engine or language is an explicit failure, never an upload.
class DeviceDictation {
  const DeviceDictation();
  static const _speech = MethodChannel(
    'com.shocknight.finance/on_device_speech',
  );

  Future<bool> available() async {
    try {
      return await _speech.invokeMethod<bool>('available') == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<String?> listen() async {
    final result = await _speech
        .invokeMethod<String>('listen')
        .timeout(
          const Duration(minutes: 2),
          onTimeout: () async {
            await cancel();
            throw PlatformException(code: 'timeout');
          },
        );
    if (result == null) return null;
    final text = cleanText(result);
    if (text.isEmpty || text.length > 12000) {
      throw PlatformException(code: 'no_match');
    }
    return text;
  }

  Future<void> cancel() async {
    try {
      await _speech.invokeMethod<void>('cancel');
    } on PlatformException {
      // The Activity also cancels the recording when it stops.
    } on MissingPluginException {
      // The native host was already disposed.
    }
  }
}

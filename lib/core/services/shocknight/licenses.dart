import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The Flutter dependency registry does not discover fonts, native AARs or
/// the root project. Read their licence texts when the user opens the list.
Stream<LicenseEntry> financeLicenses() async* {
  const sources = {
    'LICENSE': ['Shocknet Finance', 'Monekin'],
    'assets/notices/fonts.txt': ['Cairo', 'Exo 2', 'Jost', 'Nunito'],
    'assets/notices/android.txt': [
      'Tesseract4Android',
      'Tesseract OCR',
      'tessdata_fast',
      'ZXing Core',
    ],
    'assets/notices/jpeg.txt': ['libjpeg'],
    'assets/notices/png.txt': ['libpng'],
    'assets/notices/leptonica.txt': ['Leptonica'],
  };
  for (final entry in sources.entries) {
    yield LicenseEntryWithLineBreaks(
      entry.value,
      await rootBundle.loadString(entry.key),
    );
  }
}

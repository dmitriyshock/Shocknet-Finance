import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/services/shocknight/licenses.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('application, fonts and OCR notices are available offline in the Flutter bundle', () async {
    final entries = await financeLicenses().toList();
    String license(String name) => entries
        .singleWhere((e) => e.packages.contains(name))
        .paragraphs
        .map((p) => p.text)
        .join(' ');
    expect(
      license('Shocknet Finance'),
      contains('GNU AFFERO GENERAL PUBLIC LICENSE'),
    );
    expect(license('Monekin'), contains('19 November 2007'));
    for (final font in ['Cairo', 'Exo 2', 'Jost', 'Nunito']) {
      expect(license(font), contains('The $font Project Authors'));
      expect(license(font), contains('SIL OPEN FONT LICENSE'));
    }
    expect(license('libjpeg'), contains('Independent JPEG Group'));
    expect(license('libpng'), contains('PNG Reference Library'));
    expect(license('Leptonica'), contains('Redistribution'));
    expect(license('Tesseract4Android'), contains('Apache License'));
  });
}

# Локальное распознавание

При выборе изображения, фотографии или PDF обработка выполняется на Android. Приложение не пересылает документы операторам фискальных данных и сервисам OCR. QR декодируется библиотекой [ZXing](https://github.com/zxing/zxing) 3.5.4. Ссылка, прочитанная с изображения, сама по себе не запускает загрузку.

На Android 15 и новее читается текстовый слой PDF через системный PdfRenderer. При отсутствии текстового слоя и на более старых версиях Android страницы растеризуются и обрабатываются как изображения. Пределы составляют 16 МиБ на документ, 100 страниц PDF, до 12 растровых страниц, около 4 млн пикселей на кадр и 2 млн символов. Документы с паролем нужно открывать отдельно. Снимок документа может давать ошибки в цифрах, разделителях, строках и кодах. Расходы из OCR требуют проверки.

Данные фискального QR и текст из Tesseract проверяются отдельно. На снимке без напечатанных товаров QR сообщает сумму, дату и фискальные реквизиты. Название «Кассовый чек» можно заменить именем продавца при проверке. Товары и цены приложение не достраивает. При конфликте видимого текста и QR автоматическая запись расхода запрещена.

## Компоненты и лицензии

- [Tesseract4Android 4.9.0](https://github.com/adaptech-cz/Tesseract4Android) © 2019 Adaptech s.r.o., Robert Pösel, Apache-2.0. Сборка со штатными Tesseract 5.5.1, Leptonica 1.85.0, libjpeg v9f и libpng 1.6.48. Правообладатели и лицензии указаны в [репозитории обёртки](https://github.com/adaptech-cz/Tesseract4Android#dependencies).
- [Модели tessdata_fast](https://github.com/tesseract-ocr/tessdata_fast) и [ZXing Core](https://github.com/zxing/zxing/blob/master/LICENSE) распространяются на условиях Apache License 2.0. Файлы rus.traineddata и eng.traineddata скопированы без изменений. [Текст лицензии](../android/app/src/main/assets/tessdata/LICENSE) входит в APK.
- SHA-256 русской модели e16e5e036cce1d9ec2b00063cf8b54472625b9e14d893a169e2b0dedeb4df225
- SHA-256 английской модели 7d4322bd2a7749724879683fc3912cb542f19906c83bcc1a52132556427170b2

This software is based in part on the work of the Independent JPEG Group.

[Текст лицензии IJG](../assets/notices/jpeg.txt) · [Leptonica](../assets/notices/leptonica.txt) · [libpng](../assets/notices/png.txt) · [Остальные компоненты распознавания](../assets/notices/android.txt). Уведомления также доступны в приложении через раздел «О приложении».

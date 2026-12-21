# Сборка и сопровождение

Проверенная пара SDK — Flutter 3.47.9 с Dart 3.13.7. Для Android нужны JDK 21, SDK 36, Build Tools 35.0.0 и NDK 28.2.13676358.

```sh
flutter pub get
dart pub get --directory app-marketplaces/play-store
dart run build_runner build
flutter analyze --no-fatal-infos
flutter test
flutter build apk --debug
```

## Обновление из оригинала

После клонирования репозитория один раз добавьте источник обновлений. Если remote upstream уже существует, начните с fetch.

```sh
git remote add upstream https://github.com/enrique-lozano/Monekin.git
git remote set-url --push upstream DISABLED
git fetch upstream --no-tags
git switch -c feature/update-monekin main
git log --oneline HEAD..upstream/main
git merge --no-commit --no-ff upstream/main
```

До коммита проверьте изменения миграций, платных интеграций, идентификатора Android, графики и CI. При конфликте номеров миграций явно перенесите изменения схемы и проверьте обновление с предыдущей версии.

## Доступ к моделям ChatGPT

См. [проверку протокола](docs/CHATGPT.md). Платный ключ OpenAI не нужен и не запрашивается.

## Google

[Настройка Gmail, Drive, OAuth и сертификатов](docs/GOOGLE.md)

## Проверки и публикация Android

В [Actions → Android](https://github.com/dmitriyshock/Shocknet-Finance/actions/workflows/android.yml) доступна кнопка **Run workflow**. Ветка и запрос на слияние запускают тот же процесс. Команда `tool/ci_android.sh check` воспроизводит подготовку, генерацию, проверку форматирования нового модуля, анализ всего проекта и тесты. В обычной сборке получается артефакт **debug-arm64** с отдельным идентификатором `com.shocknight.finance.debug`. Подпись отладочного APK временная. Для ежедневного использования устанавливайте только релизы из [Releases](https://github.com/dmitriyshock/Shocknet-Finance/releases).

Для проекта выпущен ключ RSA 3072. Его закрытая часть и пароль хранятся вне репозитория. Сохраните их на двух защищённых носителях. Отпечаток SHA-256 сертификата релизов

```text
1C:FB:98:F4:51:61:E9:75:3C:67:C7:19:B0:1C:50:C3:8E:D2:EE:57:63:36:3A:C5:F6:86:9D:D0:FE:E8:95:67
```

Владелец репозитория может задать два значения в **Settings → Secrets and variables → Actions → New repository secret**. Файл JKS в стандартной кодировке base64 без переносов хранится в `ANDROID_KEYSTORE_BASE64`, общий пароль ключа и хранилища в `ANDROID_KEYSTORE_PASSWORD`. Имя ключа внутри хранилища — `shocknight`. Отправить их через GitHub CLI можно на доверенном компьютере с доступом к настройкам Actions. Команды читают файлы без вывода значений на экран.

```sh
repo=dmitriyshock/Shocknet-Finance
base64 < /secure/shocknight-release.jks | tr -d '\n' | gh secret set ANDROID_KEYSTORE_BASE64 -R "$repo"
tr -d '\r\n' < /secure/jks-password.txt | gh secret set ANDROID_KEYSTORE_PASSWORD -R "$repo"
```

В новой версии увеличьте обе части `version` в pubspec.yaml и опишите изменения первым разделом в CHANGELOG.md. Публикуйте тег вида `v1.0.1` только после проверки кода в main. Ключ доступен исключительно шагу подписи по тегу. Рекомендуется ограничить создание и изменение тегов `v*` владельцем репозитория. До подключения обоих секретов Actions не публикует установочные пакеты. Подмена ключа, версии, имени пакета или подписи останавливает публикацию.

При локальной сборке нужен игнорируемый файл `android/keys/key.properties`. Поле `storeFile` задаёт абсолютный путь к тому же JKS. Поля `storePassword` и `keyPassword` содержат его пароль, поле `keyAlias` содержит `shocknight`. Дайте доступ на чтение только владельцу. Никогда не загружайте этот файл, исходный JKS или пароль в Issues, Releases, артефакты и коммиты.

```sh
flutter build apk --release
tool/check_apk.sh build/app/outputs/flutter-apk/app-release.apk
```

Для установки поверх предыдущего выпуска требуются тот же идентификатор приложения, тот же сертификат и увеличенный versionCode. При ошибке подписи сохраните зашифрованную резервную копию перед любыми действиями с установкой.

## Испытание на Android

В ручном запуске Android включите **Build a universal APK and test it on Android 15**. GitHub соберёт универсальный пакет и запустит одноразовый эмулятор API 35. Тест использует отдельный временный ключ, выключает сеть внутри эмулятора и передаёт один и тот же синтетический чек через ACTION_SEND дважды. Затем перезапускает приложение, проверяет отсутствие повторной операции и открывает пять разделов. Результаты и снимки экранов находятся в **device-result**. Если изменился только проверочный скрипт, можно указать ID собственного доверенного запуска с артефактом unsigned в поле **reuse**. Повторно используемый APK не публикуется.

Тег версии всегда собирает приложение с нуля и выполняет проверку на эмуляторе перед выдачей подписи. Файл unsigned не предназначен для установки. Для обычного телефона нужен подписанный APK из Releases.

# Сборка и сопровождение

Проверенная пара SDK — Flutter 3.47.9 с Dart 3.13.7. Для Android нужны JDK 21, SDK 36, Build Tools 35.0.0 и NDK 28.2.13676358.

```sh
flutter pub get
dart pub get --directory app-marketplaces/play-store
dart run slang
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
git switch -c feature/update-monekin develop
git log --oneline HEAD..upstream/main
git merge --no-commit --no-ff upstream/main
```

До коммита проверьте изменения миграций, платных интеграций, идентификатора Android, графики и CI. При конфликте номеров миграций явно перенесите изменения схемы и проверьте обновление с предыдущей версии.

## Доступ к моделям ChatGPT

См. [проверку протокола](docs/CHATGPT.md). Платный ключ OpenAI не нужен и не запрашивается.

## Google

[Настройка Gmail, Drive, OAuth и сертификатов](docs/GOOGLE.md)

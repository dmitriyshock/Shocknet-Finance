import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/models/currency/currency.dart';

class CurrencyService {
  final AppDB db;

  CurrencyService._(this.db);
  static final CurrencyService instance = CurrencyService._(AppDB.instance);

  Future<int> insertCurrency(CurrencyInDB currency) {
    return db.into(db.currencies).insert(currency);
  }

  Future<int> deleteCurrency(String currencyCode) {
    return (db.delete(
      db.currencies,
    )..where((tbl) => tbl.code.equals(currencyCode))).go();
  }

  Future<int> updateCurrency(String currencyCode, CurrencyInDB currency) {
    return (db.update(
      db.currencies,
    )..where((tbl) => tbl.code.equals(currencyCode))).write(currency);
  }

  /// Get all the currencies available in the app, regardless if the user is using them or not.
  /// This include the default currencies that come with the app and the ones added by the user.
  Stream<List<Currency>?> getAllCurrencies() {
    return db
        .select(db.currencies)
        .map((e) => Currency.fromDB(currencyInDB: e))
        .watch();
  }

  /// Get a currency by its code
  Stream<Currency?> getCurrencyByCode(String code) {
    return (db.select(db.currencies)..where((a) => a.code.equals(code)))
        .map((e) => Currency.fromDB(currencyInDB: e))
        .watchSingleOrNull();
  }

  Stream<List<Currency>?> searchCurrencies(String? toSearch) {
    if (toSearch == null || toSearch.trim() == '') return getAllCurrencies();

    toSearch = '%${toSearch.trim()}%';

    return (db.select(db.currencies)
          ..where((a) => a.code.like(toSearch!) | a.name.like(toSearch)))
        .map((e) => Currency.fromDB(currencyInDB: e))
        .watch();
  }

  /// Get the preferred currency of the user. If not set, get the device default currency
  ///
  /// If you want to just get the code of the preferred currency, use
  /// `appStateSettings[SettingKey.preferredCurrency]` instead.
  Stream<Currency> ensureAndGetPreferredCurrency({
    bool listenToChanges = true,
  }) {
    final currencyCode = appStateSettings[SettingKey.preferredCurrency];

    if (!listenToChanges && currencyCode != null) {
      return getCurrencyByCode(currencyCode).map((currency) => currency!);
    }

    final settingService = UserSettingService.instance;

    return settingService
        .getSettingFromDB(SettingKey.preferredCurrency)
        .asyncMap((currencyCode) async {
          if (currencyCode == null) {
            currencyCode = await getDeviceDefaultCurrencyCode();

            await settingService.setItem(
              SettingKey.preferredCurrency,
              currencyCode,
            );
          }

          return (await getCurrencyByCode(currencyCode).first)!;
        });
  }

  /// Load the initial default app currencies from the seeder json file
  Future<dynamic> _getInitialCurrencies() async {
    String defaultCurrencies = await rootBundle.loadString(
      'assets/sql/initial_currencies.json',
    );

    return jsonDecode(defaultCurrencies);
  }

  Future<String> getDeviceDefaultCurrencyCode() async => 'RUB';

  /// Get the `assets/sql/initial_currencies.json` file and seed the user currencies with its info, based
  /// on the current language of the device.
  ///
  /// This function is called only when the user database is created.
  Future<void> initializeCurrencies() async {
    dynamic json = await _getInitialCurrencies();

    const systemLang = 'ru';

    for (final currency in json) {
      final currencyToPush = CurrencyInDB(
        name: currency['names'][systemLang] ?? currency['names']['en'],
        symbol: currency['symbol'],
        code: currency['code'],
        decimalPlaces: currency['decimalPlaces'] ?? 2,
        isDefault: true,
        type: currency['type'] ?? 0,
      );

      await db.into(db.currencies).insert(currencyToPush);
    }
  }
}

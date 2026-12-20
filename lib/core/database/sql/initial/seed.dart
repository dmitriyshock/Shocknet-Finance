import 'package:monekin/core/database/services/app-data/app_data_service.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';

String appDataInitialSeedSQL(int schemaVersion) {
  return """
    INSERT INTO appData VALUES 
      ('${AppDataKey.dbVersion.name}', '${schemaVersion.toStringAsFixed(0)}'), 
      ('${AppDataKey.introSeen.name}', '1'),
      ('${AppDataKey.lastExportDate.name}', null)
    """;
}

/// Initial value of the user settings in a fresh install. Settings not listed
/// here start as `null`
const Map<SettingKey, String?> initialUserSettings = {
  SettingKey.avatar: 'man',
  SettingKey.userName: 'Мои финансы',
  SettingKey.font: '0',
  SettingKey.appLanguage: 'ru',
  SettingKey.preferredCurrency: 'RUB',
  SettingKey.privateModeAtLaunch: '0',
  SettingKey.appLock: '0',
  SettingKey.accentColor: 'auto',
  SettingKey.amoledMode: '0',
  SettingKey.themeMode: 'system',
  SettingKey.defaultTransactionType: 'E',
  SettingKey.transactionSwipeLeftAction: null,
  SettingKey.transactionSwipeRightAction: null,
  SettingKey.showAllDecimals: '1',
  SettingKey.transactionTileShowTags: '1',
  SettingKey.transactionTileShowTime: '1',
  SettingKey.pendingReminders: '1',
  SettingKey.inactivityReminder: '0',
  SettingKey.autoBackupEnabled: '0',
  SettingKey.autoBackupFrequency: 'weekly',
  SettingKey.autoBackupKeep: '5',
};

String settingsInitialSeedSQL =
    """
  INSERT INTO userSettings VALUES 
  ${initialUserSettings.entries.map((e) => "('${e.key.name}', ${e.value == null ? 'null' : "'${e.value}'"})").join(',\n  ')}
""";

/// Two empty accounts with open dates that allow historical imports.
/// No synthetic payments or promotional balances.
const startingAccounts = """
INSERT INTO accounts
  (id,name,iniValueMinor,iniValueScale,date,type,iconId,displayOrder,color,currencyId)
VALUES
  ('sf-card','Карта',0,100,'1900-01-01T00:00:00.000Z','money','credit_card',1,'526FB8','RUB'),
  ('sf-cash','Наличные',0,100,'1900-01-01T00:00:00.000Z','money','wallet',2,'268675','RUB')
""";

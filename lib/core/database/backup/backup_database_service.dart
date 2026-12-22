import 'dart:io';
import 'dart:typed_data';

import 'package:csv/csv.dart';
import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/backup/auto_backup_service.dart';
import 'package:monekin/core/database/services/app-data/app_data_service.dart';
import 'package:monekin/core/database/services/shocknight/backup_service.dart';
import 'package:monekin/core/database/services/shocknight/cloud_links.dart';
import 'package:monekin/core/database/services/shocknight/history_service.dart';
import 'package:monekin/core/database/services/shocknight/legacy_import.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/transaction/transaction.dart';
import 'package:monekin/main.dart';
import 'package:path/path.dart' as path;

class BackupDatabaseService {
  AppDB db = AppDB.instance;

  File createAndReturnFile({
    required String exportPath,
    required String fileName,
  }) {
    String downloadPath = path.join(exportPath, fileName);

    File downloadFile = File(downloadPath);

    if (!downloadFile.existsSync()) {
      downloadFile.createSync(recursive: true);
    }

    return downloadFile;
  }

  Future<File> exportDatabaseFile(String exportPath) async {
    List<int> dbFileInBytes = await getDbFileInBytes();

    final file = createAndReturnFile(
      exportPath: exportPath,
      fileName:
          "monekin-${DateFormat('yyyyMMdd-Hms').format(DateTime.now())}.db",
    );

    return file.writeAsBytes(dbFileInBytes, mode: FileMode.write);
  }

  Future<Uint8List> getDbFileInBytes() async {
    // SQLite writes a consistent snapshot including committed WAL pages.
    final directory = await Directory.systemTemp.createTemp(
      'shocknight-export-',
    );
    try {
      final output = File(path.join(directory.path, 'history.db'));
      await db.customStatement('VACUUM INTO ?', [output.path]);
      return await output.readAsBytes();
    } finally {
      await directory.delete(recursive: true);
    }
  }

  /// Saves when the last backup of the database was made and how many
  /// transactions it had, to know later how many changes are not backed up.
  /// Should be called every time a `.db` backup is completed.
  Future<void> recordBackupDone({DateTime? date}) async {
    final appData = AppDataService.instance;

    final transactionCount = await TransactionService.instance
        .countTransactions(convertToPreferredCurrency: false)
        .first;

    await appData.setItem(
      AppDataKey.lastExportDate,
      (date ?? DateTime.now()).toIso8601String(),
    );
    await appData.setItem(
      AppDataKey.lastBackupTransactionCount,
      transactionCount.toString(),
    );
    await appData.setItem(AppDataKey.backupReminderSnoozedUntil, null);
  }

  String createCsvFromTransactions(
    List<MoneyTransaction> data, {
    String format = 'csv',
    String fieldSeparator = ',',
    String listSeparator = '|',
  }) {
    final dateFormatter = DateFormat('yyyy-MM-dd HH:mm:ss');
    final processedData = <List<String?>>[
      // Header
      [
        'ID',
        'Amount',
        'Date',
        'Title',
        'Note',
        'Account',
        'Currency',
        'Category',
        'Subcategory',
        'Tags',
      ],
    ];

    for (final transaction in data) {
      final category = transaction.category;

      List<String> buildRow(double amount, Account account) => [
        // ID
        transaction.id,
        // Amount
        amount.toStringAsFixed(2),
        // Date
        dateFormatter.format(transaction.date),
        // Title
        transaction.title ?? '',
        // Notes
        transaction.notes ?? '',
        // Account
        account.name,
        // Currency
        account.currencyId,
        // Category
        if (transaction.isTransfer)
          'TRANSFER'
        else if (transaction.isInvestment)
          'INVESTMENT'
        else
          category?.parentCategory?.name ?? category?.name ?? '',
        // Subcategory
        category?.parentCategory != null ? category!.name : '',
        // Tags
        transaction.tags.map((e) => e.name).join(listSeparator),
      ];

      if (transaction.isTransfer) {
        // One row per account, signed so each account's rows add up
        processedData.add(buildRow(-transaction.value, transaction.account));
        processedData.add(
          buildRow(
            transaction.valueInDestiny ?? transaction.value,
            transaction.receivingAccount!,
          ),
        );
      } else {
        processedData.add(buildRow(transaction.value, transaction.account));
      }
    }
    final csvData = Csv(fieldDelimiter: fieldSeparator).encode(processedData);
    return csvData;
  }

  Future<File> exportSpreadsheet(
    String exportPath,
    List<MoneyTransaction> data,
  ) async {
    final csvData = createCsvFromTransactions(data);

    final file = createAndReturnFile(
      exportPath: exportPath,
      fileName:
          "Transactions-${DateFormat('yyyyMMdd-Hms').format(DateTime.now())}.csv",
    );

    return file.writeAsString(csvData, mode: FileMode.writeOnly);
  }

  /// Imports a database file selected by the user. Returns true if the import was successful,
  /// false if no file was selected.
  Future<bool> importDatabase() async {
    final selectedFile = await pickAndReadSingleFile(
      type: Platform.isWindows ? FileType.custom : FileType.any,
      allowedExtensions: Platform.isWindows ? ['db'] : null,
    );

    if (selectedFile == null) {
      return false;
    }

    if (await selectedFile.length() > maxHistoryBytes) {
      throw const FormatException('too_large');
    }
    final data = await LegacyImport.read(db, await selectedFile.readAsBytes());
    final history = HistoryService(db);
    final expected = (await history.snapshot(chats: data.chats)).fingerprint;
    if (Platform.isAndroid) {
      final backup = BackupService(CloudLinks(db));
      try {
        await backup.restore(data, expected: expected);
      } finally {
        backup.close();
      }
    } else {
      await history.replace(data, expected: expected);
    }

    // The cached settings and app data still belong to the replaced database
    await UserSettingService.instance.initializeGlobalStateMap();
    await AppDataService.instance.initializeGlobalStateMap();
    await AutoBackupService.instance.resetAfterRestore();
    appStateKey.currentState?.refreshAppState();

    return true;
  }

  Future<File?> pickAndReadSingleFile({
    FileType type = FileType.any,
    List<String>? allowedExtensions,
  }) async {
    final result = await FilePicker.pickFiles(
      type: type,
      allowedExtensions: allowedExtensions,
      allowMultiple: false,
    );

    if (result == null) {
      return null;
    }

    return File(result.files.single.path!);
  }

  Future<List<List<String>>> processCsv(String csvData) async {
    return csv
        .decode(csvData)
        .map((row) => row.map((e) => e.toString()).toList())
        .toList();
  }
}

import 'package:monekin/core/database/backup/backup_database_service.dart';
import 'package:monekin/core/presentation/helpers/snackbar.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

/// Lets the user select a Monekin database file and restores it, showing the
/// feedback of the failure cases. Returns `true` only if the backup was restored.
Future<bool> pickAndRestoreBackup() async {
  try {
    final restored = await BackupDatabaseService().importDatabase();

    if (!restored) {
      MonekinSnackbar.info(SnackbarParams(t.backup.no_file_selected));
    }

    return restored;
  } catch (_) {
    MonekinSnackbar.error(SnackbarParams(t.sf.backup_integrity));
    return false;
  }
}

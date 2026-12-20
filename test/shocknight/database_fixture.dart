import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/sql/initial/seed.dart';

Future<AppDB> financeFixture() async {
  final db = AppDB.forTesting(NativeDatabase.memory());
  await db.customStatement('PRAGMA foreign_keys=ON');
  await db.customStatement(settingsInitialSeedSQL);
  await db.customStatement(appDataInitialSeedSQL(db.schemaVersion));
  await db.customStatement(
    "INSERT INTO currencies VALUES('RUB','₽','Российский рубль',2,1,0)",
  );
  await db.customStatement(startingAccounts);
  final categories = jsonDecode(
    File('assets/sql/initial_categories.json').readAsStringSync(),
  ) as List;
  for (final c in categories) {
    await db.customStatement(
      'INSERT INTO categories(id,name,iconId,color,displayOrder,type) VALUES(?,?,?,?,10,?)',
      [c['id'], c['names']['ru'], c['icon'], c['color'], c['type']],
    );
    for (final (i, sub) in ((c['subcategories'] ?? []) as List).indexed) {
      await db.customStatement(
        'INSERT INTO categories(id,name,iconId,displayOrder,parentCategoryID) VALUES(?,?,?,10,?)',
        ['${c['id']}_${i + 1}', sub['names']['ru'], sub['icon'], c['id']],
      );
    }
  }
  return db;
}

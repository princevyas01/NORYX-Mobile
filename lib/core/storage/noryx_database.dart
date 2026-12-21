import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

class NoryxDatabase {
  NoryxDatabase._();
  static final instance = NoryxDatabase._();
  Database? _db;

  Future<Database> get database async {
    if (_db != null) return _db!;
    final root = await getDatabasesPath();
    _db = await openDatabase(
      p.join(root, 'noryx_local.db'),
      version: 1,
      onCreate: (db, version) async {
        await db.execute("""
          CREATE TABLE notes (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            title TEXT NOT NULL,
            body TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
          )
        """);
        await db.execute("""
          CREATE TABLE reminders (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            body TEXT NOT NULL,
            fire_at INTEGER NOT NULL,
            created_at INTEGER NOT NULL,
            status TEXT NOT NULL DEFAULT 'scheduled'
          )
        """);
      },
    );
    return _db!;
  }

  Future<List<Map<String, Object?>>> searchNotes(String query) async {
    final db = await database;
    if (query.trim().isEmpty) {
      return db.query('notes', orderBy: 'updated_at DESC');
    }
    final term = '%${query.trim()}%';
    return db.query('notes', where: 'title LIKE ? OR body LIKE ?', whereArgs: [term, term], orderBy: 'updated_at DESC');
  }

  Future<int> saveNote({int? id, required String title, required String body}) async {
    final db = await database;
    final now = DateTime.now().millisecondsSinceEpoch;
    final record = <String, Object?>{'title': title.trim(), 'body': body.trim(), 'updated_at': now};
    if (title.trim().isEmpty && body.trim().isEmpty) {
      throw ArgumentError('A note cannot be empty.');
    }
    if (id == null) {
      record['created_at'] = now;
      return db.insert('notes', record);
    }
    await db.update('notes', record, where: 'id = ?', whereArgs: [id]);
    return id;
  }

  Future<void> deleteNote(int id) async {
    final db = await database;
    await db.delete('notes', where: 'id = ?', whereArgs: [id]);
  }

  Future<void> saveReminder({required String id, required String title, required String body, required DateTime fireAt}) async {
    final db = await database;
    await db.insert('reminders', {
      'id': id,
      'title': title,
      'body': body,
      'fire_at': fireAt.millisecondsSinceEpoch,
      'created_at': DateTime.now().millisecondsSinceEpoch,
      'status': 'scheduled',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<List<Map<String, Object?>>> listReminders() async {
    final db = await database;
    return db.query('reminders', orderBy: 'fire_at ASC');
  }

  Future<List<Map<String, Object?>>> listScheduledReminders() async {
    final db = await database;
    return db.query(
      'reminders',
      where: 'status = ?',
      whereArgs: ['scheduled'],
      orderBy: 'fire_at ASC',
    );
  }

  Future<void> cancelReminder(String id) async {
    final db = await database;
    await db.update('reminders', {'status': 'cancelled'}, where: 'id = ?', whereArgs: [id]);
  }

  Future<List<String>> listCancelledReminderIds() async {
    final db = await database;
    final rows = await db.query(
      'reminders',
      columns: ['id'],
      where: 'status = ?',
      whereArgs: ['cancelled'],
      limit: 256,
    );
    return rows.map((row) => row['id'] as String).toList(growable: false);
  }

  Future<void> reconcileReminderStatuses(Map<String, String> states) async {
    if (states.isEmpty) return;
    final allowed = <String>{'fired', 'missed', 'cancelled', 'blocked'};
    final db = await database;
    await db.transaction((transaction) async {
      for (final entry in states.entries) {
        if (!allowed.contains(entry.value)) continue;
        await transaction.update(
          'reminders',
          {'status': entry.value},
          where: 'id = ? AND status = ?',
          whereArgs: [entry.key, 'scheduled'],
        );
      }
    });
  }
}

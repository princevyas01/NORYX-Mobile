import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

class SavedContact {
  const SavedContact({
    required this.id,
    required this.name,
    required this.aliases,
    required this.phoneNumber,
    required this.directCallAllowed,
    required this.createdAt,
    required this.updatedAt,
  });

  final int id;
  final String name;
  final String aliases;
  final String phoneNumber;
  final bool directCallAllowed;
  final int createdAt;
  final int updatedAt;

  List<String> get aliasList => aliases
      .split(',')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList(growable: false);

  factory SavedContact.fromRow(Map<String, Object?> row) => SavedContact(
        id: (row['id'] as num).toInt(),
        name: '${row['name'] ?? ''}',
        aliases: '${row['aliases'] ?? ''}',
        phoneNumber: '${row['phone_number'] ?? ''}',
        directCallAllowed: ((row['direct_call_allowed'] as num?)?.toInt() ?? 1) == 1,
        createdAt: (row['created_at'] as num?)?.toInt() ?? 0,
        updatedAt: (row['updated_at'] as num?)?.toInt() ?? 0,
      );
}

class NoryxDatabase {
  NoryxDatabase._();
  static final instance = NoryxDatabase._();
  Database? _db;

  bool get isOpen => _db != null;

  Future<Database> get database async {
    if (_db != null) return _db!;
    final root = await getDatabasesPath();
    _db = await openDatabase(
      p.join(root, 'noryx_local.db'),
      version: 3,
      onCreate: (db, version) async {
        await db.execute("""
          CREATE TABLE notes (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            title TEXT NOT NULL,
            body TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            revision INTEGER NOT NULL DEFAULT 1
          )
        """);
        await db.execute("""
          CREATE TABLE reminders (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            body TEXT NOT NULL,
            fire_at INTEGER NOT NULL,
            created_at INTEGER NOT NULL,
            status TEXT NOT NULL DEFAULT 'scheduled',
            recurrence_interval_ms INTEGER NOT NULL DEFAULT 0,
            exact_requested INTEGER NOT NULL DEFAULT 0,
            completed INTEGER NOT NULL DEFAULT 0,
            schedule_revision INTEGER NOT NULL DEFAULT 1
          )
        """);
        await _createV2Tables(db);
        await _createV3Tables(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.transaction((txn) async {
            await txn.execute('ALTER TABLE notes ADD COLUMN revision INTEGER NOT NULL DEFAULT 1');
            await txn.execute('ALTER TABLE reminders ADD COLUMN recurrence_interval_ms INTEGER NOT NULL DEFAULT 0');
            await txn.execute('ALTER TABLE reminders ADD COLUMN exact_requested INTEGER NOT NULL DEFAULT 0');
            await txn.execute('ALTER TABLE reminders ADD COLUMN completed INTEGER NOT NULL DEFAULT 0');
            await txn.execute('ALTER TABLE reminders ADD COLUMN schedule_revision INTEGER NOT NULL DEFAULT 1');
            await _createV2Tables(txn);
          });
        }
        if (oldVersion < 3) {
          await db.transaction((txn) async {
            await _createV3Tables(txn);
          });
        }
      },
    );
    return _db!;
  }

  static Future<void> _createV2Tables(DatabaseExecutor db) async {
    await db.execute("""
      CREATE TABLE IF NOT EXISTS memories (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        key TEXT NOT NULL,
        value TEXT NOT NULL,
        category TEXT NOT NULL DEFAULT 'general',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    """);
    await db.execute("""
      CREATE TABLE IF NOT EXISTS document_grants (
        uri TEXT PRIMARY KEY NOT NULL,
        display_name TEXT NOT NULL,
        mime_type TEXT NOT NULL,
        size_bytes INTEGER,
        persisted_at INTEGER NOT NULL
      )
    """);
    // Optional FTS5 index; safely ignored on builds where FTS5 is absent.
    try {
      await db.execute("""
        CREATE VIRTUAL TABLE IF NOT EXISTS notes_fts USING fts5(
          title, body, content='notes', content_rowid='id', tokenize='unicode61'
        )
      """);
    } catch (_) {
      // Fallback searchNotes() uses parameterized LIKE queries.
    }
  }

  static Future<void> _createV3Tables(DatabaseExecutor db) async {
    await db.execute("""
      CREATE TABLE IF NOT EXISTS saved_contacts (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        aliases TEXT NOT NULL DEFAULT '',
        phone_number TEXT NOT NULL,
        direct_call_allowed INTEGER NOT NULL DEFAULT 1,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    """);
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

  // ---- M014 Persistent Local Memory (never uploaded) ----

  Future<List<Map<String, Object?>>> searchMemories(String query) async {
    final db = await database;
    if (query.trim().isEmpty) {
      return db.query('memories', orderBy: 'updated_at DESC');
    }
    final term = '%${query.trim()}%';
    return db.query(
      'memories',
      where: 'key LIKE ? OR value LIKE ? OR category LIKE ?',
      whereArgs: [term, term, term],
      orderBy: 'updated_at DESC',
    );
  }

  Future<int> saveMemory({
    int? id,
    required String key,
    required String value,
    String category = 'general',
  }) async {
    final trimmedKey = key.trim();
    final trimmedValue = value.trim();
    if (trimmedKey.isEmpty || trimmedValue.isEmpty) {
      throw ArgumentError('Memory key and value cannot be empty.');
    }
    final db = await database;
    final now = DateTime.now().millisecondsSinceEpoch;
    final record = <String, Object?>{
      'key': trimmedKey,
      'value': trimmedValue,
      'category': category.trim().isEmpty ? 'general' : category.trim(),
      'updated_at': now,
    };
    if (id == null) {
      record['created_at'] = now;
      return db.insert('memories', record);
    }
    await db.update('memories', record, where: 'id = ?', whereArgs: [id]);
    return id;
  }

  Future<void> deleteMemory(int id) async {
    final db = await database;
    await db.delete('memories', where: 'id = ?', whereArgs: [id]);
  }

  Future<void> clearAllMemories() async {
    final db = await database;
    await db.delete('memories');
  }

  // ---- In-App Quick Contacts (personal saved list with aliases) ----

  static String normalizePhoneNumber(String raw) {
    final trimmed = raw.trim();
    final digits = trimmed.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.length < 6 || digits.length > 15) {
      throw ArgumentError('Phone number must contain between 6 and 15 digits.');
    }
    return trimmed.startsWith('+') ? '+$digits' : digits;
  }

  Future<List<SavedContact>> listSavedContacts() async {
    final db = await database;
    final rows = await db.query('saved_contacts', orderBy: 'name COLLATE NOCASE ASC');
    return rows.map(SavedContact.fromRow).toList(growable: false);
  }

  Future<int> saveSavedContact({
    int? id,
    required String name,
    String aliases = '',
    required String phoneNumber,
    bool directCallAllowed = true,
  }) async {
    final cleanName = name.trim();
    if (cleanName.isEmpty || cleanName.length > 80) {
      throw ArgumentError('Contact name must contain 1 to 80 characters.');
    }
    final cleanNumber = normalizePhoneNumber(phoneNumber);
    final cleanAliases = aliases
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .join(', ');
    final db = await database;
    final now = DateTime.now().millisecondsSinceEpoch;
    final record = <String, Object?>{
      'name': cleanName,
      'aliases': cleanAliases,
      'phone_number': cleanNumber,
      'direct_call_allowed': directCallAllowed ? 1 : 0,
      'updated_at': now,
    };
    if (id == null) {
      record['created_at'] = now;
      return db.insert('saved_contacts', record);
    }
    await db.update('saved_contacts', record, where: 'id = ?', whereArgs: [id]);
    return id;
  }

  Future<void> deleteSavedContact(int id) async {
    final db = await database;
    await db.delete('saved_contacts', where: 'id = ?', whereArgs: [id]);
  }

  /// Resolves a voice/chat query against user-saved in-app contacts FIRST.
  /// Exact name or alias match beats partial substring match so saying
  /// "call mummy" returns only the saved Mummy entry without rummaging
  /// through phone ContactsContract.
  Future<List<SavedContact>> findSavedContacts(String query) async {
    final needle = query.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    if (needle.isEmpty) return const [];
    final all = await listSavedContacts();
    final exact = <SavedContact>[];
    final partial = <SavedContact>[];
    for (final c in all) {
      final names = [c.name, ...c.aliasList]
          .map((s) => s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' '))
          .where((s) => s.isNotEmpty)
          .toList();
      if (names.any((n) => n == needle)) {
        exact.add(c);
      } else if (names.any((n) => n.startsWith(needle) || n.contains(needle) || needle.contains(n))) {
        partial.add(c);
      }
    }
    return exact.isNotEmpty ? exact : partial;
  }
}

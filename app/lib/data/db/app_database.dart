import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../../core/config.dart';
import '../../models/landmark.dart';
import '../../models/visit.dart';

/// Local SQLite store — the single source of truth for the whole app.
///
/// The UI never reads the network directly: the API writes here, and the
/// screens read here. That is what makes offline display (requirement 8) fall
/// out for free rather than needing a separate "offline mode".
///
/// This class is deliberately isolate-safe. The WorkManager callback runs in a
/// *different* Dart isolate from the UI, so it opens its own connection to the
/// same file; SQLite's own locking arbitrates between them. Nothing is cached
/// in a static field beyond the per-isolate [Database] handle.
class AppDatabase {
  AppDatabase._();

  static final AppDatabase instance = AppDatabase._();

  static const _fileName = 'smart_landmarks.db';
  static const _version = 1;

  Database? _db;

  Future<Database> get database async => _db ??= await _open();

  Future<Database> _open() async {
    final dir = await getDatabasesPath();
    return openDatabase(
      p.join(dir, _fileName),
      version: _version,
      onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
      onCreate: (db, _) async {
        // Mirror of the server's active landmarks.
        await db.execute('''
          CREATE TABLE landmarks (
            id            INTEGER PRIMARY KEY,
            title         TEXT    NOT NULL,
            lat           REAL    NOT NULL,
            lon           REAL    NOT NULL,
            image         TEXT,
            is_active     INTEGER NOT NULL DEFAULT 1,
            visit_count   INTEGER NOT NULL DEFAULT 0,
            avg_distance  REAL    NOT NULL DEFAULT 0,
            score         REAL    NOT NULL DEFAULT 0
          )
        ''');

        // Visit history *and* the offline outbox, in one table. A row that is
        // still `queued` has no job_id and needs sending; a `pending` row has a
        // job_id and needs polling. Both are just "unsettled work" to the
        // worker, which is why one WorkManager mechanism can serve both.
        await db.execute('''
          CREATE TABLE visits (
            local_id       INTEGER PRIMARY KEY AUTOINCREMENT,
            landmark_id    INTEGER NOT NULL,
            landmark_title TEXT    NOT NULL,
            user_lat       REAL    NOT NULL,
            user_lon       REAL    NOT NULL,
            created_at     INTEGER NOT NULL,
            status         TEXT    NOT NULL,
            job_id         INTEGER,
            distance       REAL,
            error          TEXT,
            attempts       INTEGER NOT NULL DEFAULT 0
          )
        ''');
        await db.execute(
          'CREATE INDEX idx_visits_status ON visits(status, created_at)',
        );

        // A soft-deleted landmark vanishes from get_landmarks, so without a
        // local record of what we deleted there is no way to offer Restore —
        // the id would be gone from every list the app can see.
        await db.execute('''
          CREATE TABLE deleted_landmarks (
            id         INTEGER PRIMARY KEY,
            title      TEXT    NOT NULL,
            deleted_at INTEGER NOT NULL
          )
        ''');

        // Small key/value table for things like "when did we last sync".
        await db.execute(
          'CREATE TABLE meta (k TEXT PRIMARY KEY, v TEXT NOT NULL)',
        );
      },
    );
  }

  // ---------------------------------------------------------------- landmarks

  /// Replaces the cached landmark set with what the server just returned.
  ///
  /// Done in one transaction with a delete-then-insert so that soft-deleted
  /// landmarks disappear locally too (requirement 7) instead of lingering
  /// forever because an upsert never removes anything.
  Future<void> replaceLandmarks(List<Landmark> landmarks) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('landmarks');
      final batch = txn.batch();
      for (final l in landmarks) {
        batch.insert(
          'landmarks',
          l.toDbMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
    await setMeta('last_sync', '${DateTime.now().millisecondsSinceEpoch}');
  }

  Future<List<Landmark>> getLandmarks() async {
    final db = await database;
    final rows = await db.query(
      'landmarks',
      where: 'is_active = 1',
      orderBy: 'title COLLATE NOCASE ASC',
    );
    return rows.map(Landmark.fromDbMap).toList();
  }

  Future<Landmark?> getLandmark(int id) async {
    final db = await database;
    final rows = await db.query(
      'landmarks',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : Landmark.fromDbMap(rows.first);
  }

  /// Local-only hide, so a soft delete feels instant without waiting for a
  /// full refetch. The next successful refresh is authoritative either way.
  /// The title is kept in [deleted_landmarks] so Restore has something to name.
  Future<void> markLandmarkInactive(int id, String title) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.update(
        'landmarks',
        {'is_active': 0},
        where: 'id = ?',
        whereArgs: [id],
      );
      await txn.insert('deleted_landmarks', {
        'id': id,
        'title': title,
        'deleted_at': DateTime.now().millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  /// Landmarks this device soft-deleted, most recent first.
  Future<List<({int id, String title, DateTime deletedAt})>>
  getDeletedLandmarks() async {
    final db = await database;
    final rows = await db.query('deleted_landmarks', orderBy: 'deleted_at DESC');
    return rows
        .map(
          (r) => (
            id: asInt(r['id']) ?? 0,
            title: (r['title'] ?? '').toString(),
            deletedAt: DateTime.fromMillisecondsSinceEpoch(
              asInt(r['deleted_at']) ?? 0,
            ),
          ),
        )
        .toList();
  }

  Future<void> clearDeletedRecord(int id) async {
    final db = await database;
    await db.delete('deleted_landmarks', where: 'id = ?', whereArgs: [id]);
  }

  // ------------------------------------------------------------------- visits

  /// Inserts a brand new visit and returns its local id.
  Future<int> insertVisit(Visit visit) async {
    final db = await database;
    return db.insert('visits', visit.toDbMap()..remove('local_id'));
  }

  Future<List<Visit>> getVisits({int limit = 200}) async {
    final db = await database;
    final rows = await db.query(
      'visits',
      orderBy: 'created_at DESC',
      limit: limit,
    );
    return rows.map(Visit.fromDbMap).toList();
  }

  /// Everything the background worker still has to push or poll, oldest first
  /// so the queue drains in the order the user created it.
  Future<List<Visit>> getUnsettledVisits() async {
    final db = await database;
    final rows = await db.query(
      'visits',
      where: 'status IN (?, ?)',
      whereArgs: [VisitStatus.queued.name, VisitStatus.pending.name],
      orderBy: 'created_at ASC',
    );
    return rows.map(Visit.fromDbMap).toList();
  }

  Future<int> countUnsettledVisits() async {
    final db = await database;
    final r = await db.rawQuery(
      'SELECT COUNT(*) c FROM visits WHERE status IN (?, ?)',
      [VisitStatus.queued.name, VisitStatus.pending.name],
    );
    return asInt(r.first['c']) ?? 0;
  }

  Future<void> updateVisit(
    int localId, {
    VisitStatus? status,
    int? jobId,
    double? distance,
    String? error,
    int? attempts,
  }) async {
    final db = await database;
    await db.update(
      'visits',
      {
        'status': ?status?.name,
        'job_id': ?jobId,
        'distance': ?distance,
        // Explicitly allow clearing a stale error on a later success.
        'error': error,
        'attempts': ?attempts,
      },
      where: 'local_id = ?',
      whereArgs: [localId],
    );
  }

  /// Bumps the visit_count/avg_distance we show locally after a visit resolves,
  /// so the list reacts immediately instead of looking stale until the next
  /// refresh. The server's own numbers win on the next successful fetch.
  Future<void> noteLocalVisit(int landmarkId) async {
    final db = await database;
    await db.rawUpdate(
      'UPDATE landmarks SET visit_count = visit_count + 1 WHERE id = ?',
      [landmarkId],
    );
  }

  // --------------------------------------------------------------------- meta

  Future<void> setMeta(String k, String v) async {
    final db = await database;
    await db.insert('meta', {
      'k': k,
      'v': v,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<String?> getMeta(String k) async {
    final db = await database;
    final rows = await db.query(
      'meta',
      where: 'k = ?',
      whereArgs: [k],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first['v'] as String?;
  }

  Future<DateTime?> get lastSync async {
    final raw = await getMeta('last_sync');
    final ms = asInt(raw);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  /// Backoff delay for a row that has already been tried [attempts] times.
  static Duration backoffFor(int attempts) {
    final i = attempts.clamp(0, Config.pollBackoff.length - 1);
    return Config.pollBackoff[i];
  }
}

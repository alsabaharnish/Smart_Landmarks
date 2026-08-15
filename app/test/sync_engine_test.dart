// Tests for the background sync logic — the queued -> pending -> done state
// machine that requirements 8 and 10 both ride on.
//
// SyncEngine deliberately depends on nothing from Flutter, so this runs on the
// Dart VM with no emulator, no network and no real database: the API is faked
// and the database is an in-memory stand-in implementing the same surface.
//
// Run with: flutter test
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_landmarks/core/config.dart';
import 'package:smart_landmarks/data/api/landmark_api.dart';
import 'package:smart_landmarks/data/db/app_database.dart';
import 'package:smart_landmarks/models/landmark.dart';
import 'package:smart_landmarks/models/visit.dart';
import 'package:smart_landmarks/models/visit_job.dart';
import 'package:smart_landmarks/workers/sync_engine.dart';

/// Scripted API. Each visit gets a job that reports `pending` for a set number
/// of polls before resolving, which is exactly the behaviour the real backend
/// shows: the distance is never ready on the first look.
class FakeApi implements LandmarkApi {
  FakeApi({
    this.pollsBeforeDone = 1,
    this.distance = 123.45,
    this.failWith,
    this.jobOutcome = 'done',
  });

  /// When set, every call throws this instead of succeeding.
  ApiException? failWith;

  final int pollsBeforeDone;
  final double distance;

  /// Terminal state the job settles into: 'done' or 'failed'.
  final String jobOutcome;

  int visitCalls = 0;
  int pollCalls = 0;
  final Map<int, int> _pollsSeen = {};
  int _nextJobId = 100;

  @override
  Future<VisitJob> visitLandmark({
    required int landmarkId,
    required double userLat,
    required double userLon,
  }) async {
    visitCalls++;
    if (failWith != null) throw failWith!;
    return VisitJob(jobId: _nextJobId++, status: 'pending');
  }

  @override
  Future<VisitJob> getJobStatus(int jobId) async {
    pollCalls++;
    if (failWith != null) throw failWith!;
    final seen = (_pollsSeen[jobId] ?? 0) + 1;
    _pollsSeen[jobId] = seen;

    if (seen <= pollsBeforeDone) {
      return VisitJob(jobId: jobId, status: 'pending');
    }
    if (jobOutcome == 'failed') {
      return VisitJob(jobId: jobId, status: 'failed', error: 'server said no');
    }
    return VisitJob(jobId: jobId, status: 'done', distance: distance);
  }

  @override
  Future<List<Landmark>> getLandmarks() async {
    if (failWith != null) throw failWith!;
    return const [];
  }

  @override
  Future<int> createLandmark({
    required String title,
    required double lat,
    required double lon,
    dynamic image,
  }) async => 1;

  @override
  Future<void> deleteLandmark(int id) async {}

  @override
  Future<void> restoreLandmark(int id) async {}

  @override
  void close() {}

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// In-memory stand-in for the sqflite-backed store. Only the methods SyncEngine
/// actually calls are meaningful.
class FakeDb implements AppDatabase {
  final Map<int, Visit> rows = {};
  final Map<int, int> localVisitBumps = {};
  int _nextId = 1;

  int add({
    VisitStatus status = VisitStatus.queued,
    int? jobId,
    int attempts = 0,
  }) {
    final id = _nextId++;
    rows[id] = Visit(
      localId: id,
      landmarkId: 7,
      landmarkTitle: 'Ahsan Manzil',
      userLat: 23.78,
      userLon: 90.41,
      createdAt: DateTime(2026, 8, 14),
      status: status,
      jobId: jobId,
      attempts: attempts,
    );
    return id;
  }

  /// Reads are counted so a test can make a *specific* one fail. runOnce()
  /// reads twice — once to pick up work, once to report what is left — and the
  /// second read is the one that used to sit outside the try block.
  int reads = 0;

  /// When set, getUnsettledVisits throws from this read onwards (1-based).
  int? failFromRead;

  @override
  Future<List<Visit>> getUnsettledVisits() async {
    reads++;
    if (failFromRead != null && reads >= failFromRead!) {
      throw StateError('database unavailable');
    }
    return rows.values.where((v) => !v.isSettled).toList()
      ..sort((a, b) => a.localId.compareTo(b.localId));
  }

  @override
  Future<void> updateVisit(
    int localId, {
    VisitStatus? status,
    int? jobId,
    double? distance,
    String? error,
    int? attempts,
  }) async {
    final old = rows[localId]!;
    rows[localId] = Visit(
      localId: old.localId,
      landmarkId: old.landmarkId,
      landmarkTitle: old.landmarkTitle,
      userLat: old.userLat,
      userLon: old.userLon,
      createdAt: old.createdAt,
      status: status ?? old.status,
      jobId: jobId ?? old.jobId,
      distance: distance ?? old.distance,
      error: error,
      attempts: attempts ?? old.attempts,
    );
  }

  @override
  Future<void> noteLocalVisit(int landmarkId) async {
    localVisitBumps[landmarkId] = (localVisitBumps[landmarkId] ?? 0) + 1;
  }

  @override
  Future<void> replaceLandmarks(List<Landmark> landmarks) async {}

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('SyncEngine — happy path', () {
    test('a queued visit is sent and becomes pending with a job id', () async {
      final db = FakeDb();
      final api = FakeApi();
      final id = db.add();

      final outcome = await SyncEngine(api: api, db: db).runOnce();

      expect(api.visitCalls, 1);
      expect(db.rows[id]!.status, VisitStatus.pending);
      expect(db.rows[id]!.jobId, isNotNull);
      // Still unsettled — the distance has not arrived yet.
      expect(outcome.hasWork, true);
      expect(outcome.resolved, 0);
    });

    test('a pending job that is still pending is not resolved early', () async {
      final db = FakeDb();
      final api = FakeApi(pollsBeforeDone: 2);
      final id = db.add(status: VisitStatus.pending, jobId: 42);

      await SyncEngine(api: api, db: db).runOnce();

      expect(db.rows[id]!.status, VisitStatus.pending);
      expect(db.rows[id]!.distance, isNull);
      // The attempt counter drives the backoff, so it has to move.
      expect(db.rows[id]!.attempts, 1);
    });

    test('the distance lands once the job reports done', () async {
      final db = FakeDb();
      final api = FakeApi(pollsBeforeDone: 1, distance: 8109.71);
      final id = db.add(status: VisitStatus.pending, jobId: 42);
      final engine = SyncEngine(api: api, db: db);

      await engine.runOnce(); // still pending
      final outcome = await engine.runOnce(); // resolves

      expect(db.rows[id]!.status, VisitStatus.done);
      expect(db.rows[id]!.distance, 8109.71);
      expect(outcome.resolved, 1);
      expect(outcome.hasWork, false);
      // The local visit count should have been bumped for the UI.
      expect(db.localVisitBumps[7], 1);
    });

    test('queued -> pending -> done across repeated passes', () async {
      final db = FakeDb();
      final api = FakeApi(pollsBeforeDone: 1);
      final id = db.add();
      final engine = SyncEngine(api: api, db: db);

      await engine.runOnce();
      expect(db.rows[id]!.status, VisitStatus.pending);
      await engine.runOnce();
      expect(db.rows[id]!.status, VisitStatus.pending);
      await engine.runOnce();
      expect(db.rows[id]!.status, VisitStatus.done);
    });

    test('a server-side job failure is recorded, not retried forever', () async {
      final db = FakeDb();
      final api = FakeApi(pollsBeforeDone: 0, jobOutcome: 'failed');
      final id = db.add(status: VisitStatus.pending, jobId: 42);

      await SyncEngine(api: api, db: db).runOnce();

      expect(db.rows[id]!.status, VisitStatus.failed);
      expect(db.rows[id]!.error, 'server said no');
    });
  });

  group('SyncEngine — offline and errors', () {
    test('a network failure leaves the visit queued for later', () async {
      final db = FakeDb();
      final api = FakeApi()..failWith = ApiException(0, 'No internet');
      final id = db.add();

      final outcome = await SyncEngine(api: api, db: db).runOnce();

      // Requirement 8: the visit is not lost, it waits.
      expect(db.rows[id]!.status, VisitStatus.queued);
      expect(db.rows[id]!.attempts, 1);
      expect(outcome.offline, true);
      expect(outcome.hasWork, true);
    });

    test('an outage stops the pass instead of burning every row\'s budget',
        () async {
      final db = FakeDb();
      final api = FakeApi()..failWith = ApiException(0, 'No internet');
      db.add();
      final second = db.add();

      await SyncEngine(api: api, db: db).runOnce();

      // Only the first row was attempted; the rest keep their attempt counts
      // so their backoff is not inflated by an outage they never hit.
      expect(api.visitCalls, 1);
      expect(db.rows[second]!.attempts, 0);
    });

    test('a rejected key fails immediately rather than retrying', () async {
      final db = FakeDb();
      final api = FakeApi()
        ..failWith = ApiException(403, 'API key rejected (403)');
      final id = db.add();

      final outcome = await SyncEngine(api: api, db: db).runOnce();

      expect(db.rows[id]!.status, VisitStatus.failed);
      expect(db.rows[id]!.error, contains('403'));
      // Terminal, so this is not an "offline" outcome and nothing is left.
      expect(outcome.offline, false);
      expect(outcome.hasWork, false);
    });

    test('an unknown job id is terminal', () async {
      final db = FakeDb();
      final api = FakeApi()..failWith = ApiException(404, 'job_not_found');
      final id = db.add(status: VisitStatus.pending, jobId: 999);

      await SyncEngine(api: api, db: db).runOnce();

      expect(db.rows[id]!.status, VisitStatus.failed);
    });

    test('a row gives up after the attempt budget is exhausted', () async {
      final db = FakeDb();
      final api = FakeApi(pollsBeforeDone: 9999);
      final id = db.add(
        status: VisitStatus.pending,
        jobId: 42,
        attempts: Config.maxAttempts - 1,
      );

      await SyncEngine(api: api, db: db).runOnce();

      expect(db.rows[id]!.status, VisitStatus.failed);
      expect(db.rows[id]!.error, contains('Gave up'));
    });

    test('a pending row with no job id is requeued rather than stuck', () async {
      final db = FakeDb();
      final api = FakeApi();
      final id = db.add(status: VisitStatus.pending);

      await SyncEngine(api: api, db: db).runOnce();

      expect(db.rows[id]!.status, VisitStatus.queued);
    });

    test('an empty queue does no work at all', () async {
      final db = FakeDb();
      final api = FakeApi();

      final outcome = await SyncEngine(api: api, db: db).runOnce();

      expect(api.visitCalls, 0);
      expect(api.pollCalls, 0);
      expect(outcome.hasWork, false);
    });
  });

  // runOnce() documents itself as never throwing, and the WorkManager callback
  // relies on that: an exception there becomes an opaque failed task with no
  // diagnostics and no re-arm.
  group('SyncEngine — never throws', () {
    test('a database that fails on the first read yields an empty pass', () async {
      final db = FakeDb()..failFromRead = 1;
      final api = FakeApi();

      final outcome = await SyncEngine(api: api, db: db).runOnce();

      expect(outcome.hasWork, false);
      expect(api.visitCalls, 0);
    });

    test('a database that fails on the final read still reports work', () async {
      final db = FakeDb();
      db.add();
      // Let the work happen, then fail the closing "what is left?" read.
      db.failFromRead = 2;
      final api = FakeApi();

      final outcome = await SyncEngine(api: api, db: db).runOnce();

      // The visit was sent, so the pass was not wasted...
      expect(api.visitCalls, 1);
      // ...but with the tally unreadable it must claim outstanding work, so the
      // worker re-arms rather than concluding the queue is empty.
      expect(outcome.hasWork, true);
    });
  });

  group('backoff', () {
    test('grows with attempts and then plateaus', () async {
      final first = AppDatabase.backoffFor(0);
      final later = AppDatabase.backoffFor(3);
      final capped = AppDatabase.backoffFor(999);

      expect(first, Config.pollBackoff.first);
      expect(later > first, true);
      // Clamped rather than throwing on an out-of-range attempt count.
      expect(capped, Config.pollBackoff.last);
    });
  });
}

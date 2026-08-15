import '../core/config.dart';
import '../data/api/landmark_api.dart';
import '../data/db/app_database.dart';
import '../models/visit.dart';

/// Outcome of one sync pass, used to decide whether to re-arm the worker.
class SyncOutcome {
  /// Visits still queued or pending after this pass.
  final int remaining;

  /// Lowest attempt count among the remaining rows, so the caller can pick the
  /// gentlest backoff that is still appropriate.
  final int minAttempts;

  /// Visits that reached `done` during this pass — worth refreshing scores for.
  final int resolved;

  /// True when the pass stopped because the network was unreachable, as
  /// opposed to finishing its work.
  final bool offline;

  const SyncOutcome({
    this.remaining = 0,
    this.minAttempts = 0,
    this.resolved = 0,
    this.offline = false,
  });

  bool get hasWork => remaining > 0;
}

/// The actual background work, kept free of any Flutter/UI dependency so it can
/// run identically in the WorkManager isolate and in a plain Dart test.
///
/// This single routine covers both halves of requirement 10, because they are
/// the same problem: a `queued` visit needs *sending*, a `pending` visit needs
/// *polling*, and either can fail because the network is down. Walking one
/// table of unsettled rows handles the offline outbox (requirement 8) and the
/// async job polling in one pass.
class SyncEngine {
  final LandmarkApi api;
  final AppDatabase db;

  SyncEngine({LandmarkApi? api, AppDatabase? db})
    : api = api ?? LandmarkApi(),
      db = db ?? AppDatabase.instance;

  /// Advances every unsettled visit by one step.
  ///
  /// Never throws: a background worker that throws just gets retried by the OS
  /// with no useful diagnostics, so every failure is folded into the row's own
  /// state and reported through [SyncOutcome].
  Future<SyncOutcome> runOnce() async {
    List<Visit> pendingWork;
    try {
      pendingWork = await db.getUnsettledVisits();
    } catch (_) {
      return const SyncOutcome();
    }
    if (pendingWork.isEmpty) return const SyncOutcome();

    var resolved = 0;
    var offline = false;

    for (final visit in pendingWork) {
      // Once the network is clearly down there is no point hammering the rest
      // of the queue; leave them untouched so their attempt counts (and so
      // their backoff) do not inflate for a reason that is not their fault.
      if (offline) break;

      try {
        switch (visit.status) {
          case VisitStatus.queued:
            await _send(visit);
          case VisitStatus.pending:
            if (await _poll(visit)) resolved++;
          case VisitStatus.done:
          case VisitStatus.failed:
            break;
        }
      } on ApiException catch (e) {
        offline = await _handleApiError(visit, e);
      } catch (e) {
        await _bumpAttempts(visit, 'Unexpected error: $e');
      }
    }

    // This read is inside the try as well: the method promises never to throw,
    // and a failure here would escape into the WorkManager callback, where it
    // surfaces only as an opaque failed task.
    try {
      final remaining = await db.getUnsettledVisits();
      return SyncOutcome(
        remaining: remaining.length,
        minAttempts: remaining.isEmpty
            ? 0
            : remaining.map((v) => v.attempts).reduce((a, b) => a < b ? a : b),
        resolved: resolved,
        offline: offline,
      );
    } catch (_) {
      // Report the work as still outstanding so the worker re-arms and tries
      // again, rather than declaring an empty queue we could not actually read.
      return SyncOutcome(remaining: 1, resolved: resolved, offline: offline);
    }
  }

  /// Pushes a queued visit to the server and records the job id it hands back.
  Future<void> _send(Visit visit) async {
    final job = await api.visitLandmark(
      landmarkId: visit.landmarkId,
      userLat: visit.userLat,
      userLon: visit.userLon,
    );
    await db.updateVisit(
      visit.localId,
      status: VisitStatus.pending,
      jobId: job.jobId,
      // Reset the counter: the send succeeded, so polling starts with a fresh
      // (short) backoff rather than inheriting the delay of a long outage.
      attempts: 0,
      error: null,
    );
  }

  /// Polls one job. Returns true when it settled as `done` on this pass.
  Future<bool> _poll(Visit visit) async {
    final jobId = visit.jobId;
    if (jobId == null) {
      // Shouldn't happen, but a pending row with no job id can never resolve,
      // so send it back to the queue rather than polling forever.
      await db.updateVisit(visit.localId, status: VisitStatus.queued);
      return false;
    }

    final job = await api.getJobStatus(jobId);

    if (job.isDone) {
      await db.updateVisit(
        visit.localId,
        status: VisitStatus.done,
        distance: job.distance,
        error: null,
      );
      await db.noteLocalVisit(visit.landmarkId);
      return true;
    }
    if (job.isFailed) {
      await db.updateVisit(
        visit.localId,
        status: VisitStatus.failed,
        error: job.error ?? 'The server could not process this visit.',
      );
      return false;
    }

    // Still pending: count the attempt so the next delay grows.
    await _bumpAttempts(visit, null);
    return false;
  }

  /// Applies the retry policy. Returns true when the failure means "offline",
  /// which tells [runOnce] to stop early.
  Future<bool> _handleApiError(Visit visit, ApiException e) async {
    // A rejected key or a job the server has never heard of will not fix
    // itself. Retrying burns battery and hides the real problem from the user.
    if (e.isAuthError || e.isNotFound) {
      await db.updateVisit(
        visit.localId,
        status: VisitStatus.failed,
        error: e.message,
      );
      return false;
    }

    await _bumpAttempts(visit, e.message);
    // statusCode 0 is our marker for "never reached the server".
    return e.statusCode == 0;
  }

  /// Increments the attempt counter, retiring the row once it has had enough.
  Future<void> _bumpAttempts(Visit visit, String? error) async {
    final next = visit.attempts + 1;
    if (next >= Config.maxAttempts) {
      await db.updateVisit(
        visit.localId,
        status: VisitStatus.failed,
        attempts: next,
        error: error ?? 'Gave up after ${Config.maxAttempts} attempts.',
      );
      return;
    }
    await db.updateVisit(visit.localId, attempts: next, error: error);
  }

  /// Refreshes the cached landmark list. Separated from visit handling because
  /// a failure here must not stop the queue from draining.
  Future<bool> refreshLandmarks() async {
    try {
      await db.replaceLandmarks(await api.getLandmarks());
      return true;
    } catch (_) {
      return false;
    }
  }
}

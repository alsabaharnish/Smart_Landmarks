import 'package:flutter/foundation.dart';
import 'package:workmanager/workmanager.dart';

import '../data/db/app_database.dart';
import 'sync_engine.dart';

/// WorkManager plumbing for requirement 10.
///
/// Two registrations, both backed by Android's real WorkManager (the
/// `workmanager` plugin is a thin wrapper over `androidx.work`), so the work
/// survives process death and only runs when there is a network:
///
///  * [_oneOffTask] — a self-re-arming one-off. After a visit is created we
///    schedule one; when it runs and the job is still `pending`, it schedules
///    the next one with a longer delay. This is how we poll on a seconds-scale
///    cadence without a `Timer` loop and without the 15-minute floor that
///    periodic work has.
///  * [_periodicTask] — a 15-minute safety net. If the app is killed while the
///    chain is broken, or the device was offline for a long stretch, this still
///    picks the queue back up on its own.
class SyncScheduler {
  SyncScheduler._();

  static const _oneOffTask = 'sl.sync.oneoff';

  /// Public so [callbackDispatcher] can recognise the periodic run without
  /// repeating the literal — a mismatch there fails silently.
  static const periodicTask = 'sl.sync.periodic';
  static const _oneOffName = 'smart-landmarks-sync';
  static const _periodicName = 'smart-landmarks-sync-periodic';

  /// Only run when a network is actually available — WorkManager then holds
  /// the work until connectivity returns, which is exactly the "sync queued
  /// requests when internet is available" half of requirement 8.
  static final _networkRequired = Constraints(
    networkType: NetworkType.connected,
  );

  /// Memoised so registration happens exactly once, whoever gets there first.
  static Future<void>? _ready;

  /// Set inside the WorkManager background isolate.
  ///
  /// Statics are per-isolate, so the worker starts with a fresh [_ready] and
  /// would otherwise re-run [_initialize] every time it re-arms itself. That
  /// re-registers the periodic task with ExistingPeriodicWorkPolicy.update on
  /// every pass, which pushes its next run 15 minutes further out each time —
  /// quietly disabling the very safety net it is supposed to be. The plugin is
  /// already initialised natively over here, so initialisation is skipped.
  static bool inBackgroundIsolate = false;

  /// Registers the callback entry point and the safety-net periodic task.
  ///
  /// Never throws and never blocks a caller indefinitely: if Play Services is
  /// slow or unavailable, background sync degrades but the app keeps working,
  /// which is a much better outcome than a UI stuck waiting on it.
  static Future<void> ensureInitialized() => _ready ??= _initialize();

  static Future<void> _initialize() async {
    try {
      await Workmanager().initialize(callbackDispatcher);
      await Workmanager().registerPeriodicTask(
        _periodicName,
        periodicTask,
        frequency: const Duration(minutes: 15),
        constraints: _networkRequired,
        existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
        backoffPolicy: BackoffPolicy.exponential,
        backoffPolicyDelay: const Duration(seconds: 30),
      );
    } catch (e) {
      debugPrint('[sync] WorkManager registration failed: $e');
      // Clear the memo so a later call can retry rather than being stuck with
      // a permanently failed future.
      _ready = null;
    }
  }

  /// Asks for a sync pass in [delay]. `replace` is deliberate: there is only
  /// ever one outstanding sync, so a burst of visits collapses into a single
  /// piece of scheduled work rather than a pile-up.
  ///
  /// Failures are swallowed on purpose. Callers use this to say "some work is
  /// pending"; if scheduling fails, the visit is already durable in SQLite and
  /// the periodic task will find it later. Letting this throw would fail a
  /// visit that had in fact been recorded successfully.
  static Future<void> requestSync({
    Duration delay = const Duration(seconds: 5),
  }) async {
    try {
      if (!inBackgroundIsolate) await ensureInitialized();
      await Workmanager().registerOneOffTask(
        _oneOffName,
        _oneOffTask,
        initialDelay: delay,
        constraints: _networkRequired,
        existingWorkPolicy: ExistingWorkPolicy.replace,
        backoffPolicy: BackoffPolicy.exponential,
        backoffPolicyDelay: const Duration(seconds: 15),
      );
    } catch (e) {
      debugPrint('[sync] could not schedule sync: $e');
    }
  }
}

/// Entry point invoked on a background isolate. The pragma keeps it alive
/// through tree shaking in release builds.
@pragma('vm:entry-point')
void callbackDispatcher() {
  SyncScheduler.inBackgroundIsolate = true;

  Workmanager().executeTask((taskName, inputData) async {
    final engine = SyncEngine();
    final outcome = await engine.runOnce();

    // Once something resolved, the server's scores and visit counts have moved,
    // so refresh the cache while we already have a network connection.
    if (outcome.resolved > 0 || taskName == SyncScheduler.periodicTask) {
      await engine.refreshLandmarks();
    }

    if (outcome.hasWork) {
      // Still unfinished business. Re-arm with a delay based on how many times
      // the least-tried row has already been attempted, so a job that is simply
      // slow gets polled quickly at first and then progressively less often.
      final delay = outcome.offline
          // Offline: no point trying again soon. The network constraint will
          // gate it anyway, but a longer delay avoids a wake-up storm.
          ? const Duration(minutes: 5)
          : AppDatabase.backoffFor(outcome.minAttempts);
      await SyncScheduler.requestSync(delay: delay);
    }

    debugPrint(
      '[sync] task=$taskName resolved=${outcome.resolved} '
      'remaining=${outcome.remaining} offline=${outcome.offline}',
    );
    return true;
  });
}

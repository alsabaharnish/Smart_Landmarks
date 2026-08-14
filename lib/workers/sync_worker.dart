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
  static const _periodicTask = 'sl.sync.periodic';
  static const _oneOffName = 'smart-landmarks-sync';
  static const _periodicName = 'smart-landmarks-sync-periodic';

  /// Only run when a network is actually available — WorkManager then holds
  /// the work until connectivity returns, which is exactly the "sync queued
  /// requests when internet is available" half of requirement 8.
  static final _networkRequired = Constraints(
    networkType: NetworkType.connected,
  );

  static Future<void> initialize() async {
    await Workmanager().initialize(callbackDispatcher);
    await Workmanager().registerPeriodicTask(
      _periodicName,
      _periodicTask,
      frequency: const Duration(minutes: 15),
      constraints: _networkRequired,
      existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
      backoffPolicy: BackoffPolicy.exponential,
      backoffPolicyDelay: const Duration(seconds: 30),
    );
  }

  /// Asks for a sync pass in [delay]. `replace` is deliberate: there is only
  /// ever one outstanding sync, so a burst of visits collapses into a single
  /// piece of scheduled work rather than a pile-up.
  static Future<void> requestSync({
    Duration delay = const Duration(seconds: 5),
  }) async {
    await Workmanager().registerOneOffTask(
      _oneOffName,
      _oneOffTask,
      initialDelay: delay,
      constraints: _networkRequired,
      existingWorkPolicy: ExistingWorkPolicy.replace,
      backoffPolicy: BackoffPolicy.exponential,
      backoffPolicyDelay: const Duration(seconds: 15),
    );
  }
}

/// Entry point invoked on a background isolate. The pragma keeps it alive
/// through tree shaking in release builds.
@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((taskName, inputData) async {
    final engine = SyncEngine();
    final outcome = await engine.runOnce();

    // Once something resolved, the server's scores and visit counts have moved,
    // so refresh the cache while we already have a network connection.
    if (outcome.resolved > 0 || taskName == 'sl.sync.periodic') {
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

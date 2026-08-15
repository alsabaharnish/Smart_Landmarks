import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

import '../../core/location_service.dart';
import '../../models/landmark.dart';
import '../../models/visit.dart';
import '../../workers/sync_engine.dart';
import '../../workers/sync_worker.dart';
import '../api/landmark_api.dart';
import '../db/app_database.dart';

/// Single source of truth for the UI.
///
/// The screens never touch [LandmarkApi] directly. They read whatever is in
/// SQLite and listen for changes; the network only ever *writes into* the
/// database. That inversion is what makes requirement 8 work — with no
/// connection the same code path simply reads the last cached rows, and there
/// is no separate "offline mode" to keep in sync with the online one.
class LandmarkRepository extends ChangeNotifier {
  final LandmarkApi _api;
  final AppDatabase _db;
  final LocationService _location;

  /// Deliberately built from the resolved fields rather than the constructor
  /// arguments. Passing the nullable arguments straight through would let
  /// SyncEngine construct a *second* LandmarkApi — and its http client would
  /// never be closed, because dispose() only knows about [_api].
  late final SyncEngine _engine = SyncEngine(api: _api, db: _db);

  LandmarkRepository({
    LandmarkApi? api,
    AppDatabase? db,
    LocationService? location,
  }) : _api = api ?? LandmarkApi(),
       _db = db ?? AppDatabase.instance,
       _location = location ?? LocationService();

  List<Landmark> _landmarks = const [];
  List<Visit> _visits = const [];
  bool _loading = true;
  bool _refreshing = false;
  bool _online = true;
  DateTime? _lastSync;
  String? _lastError;

  StreamSubscription<List<ConnectivityResult>>? _connSub;
  Timer? _watch;

  List<Landmark> get landmarks => _landmarks;
  List<Visit> get visits => _visits;
  bool get isLoading => _loading;
  bool get isRefreshing => _refreshing;
  bool get isOnline => _online;
  DateTime? get lastSync => _lastSync;
  String? get lastError => _lastError;

  /// Visits that have not settled yet — drives the "syncing" badge.
  int get unsettledCount => _visits.where((v) => !v.isSettled).length;

  /// Reads the cache first so the UI has content on the very first frame, then
  /// goes to the network. On a cold start with no connection the user still
  /// sees data, which is the whole point of requirement 8.
  /// Nothing here may throw. It is started with `..bootstrap()` and never
  /// awaited, so an escaping exception would be an unhandled async error that
  /// also leaves [_loading] true forever — an app stuck on a spinner with no
  /// way out. Every stage is allowed to fail independently instead.
  Future<void> bootstrap() async {
    // `finally` rather than a trailing statement: the spinner has to come down
    // even if the cache read is what failed.
    try {
      await _loadFromCache();
    } catch (e) {
      _lastError = 'Could not open local storage: $e';
    } finally {
      _loading = false;
      notifyListeners();
    }

    try {
      _connSub = Connectivity().onConnectivityChanged.listen(_onConnectivity);
      _online = await _checkOnline();
    } catch (e) {
      debugPrint('[repo] connectivity unavailable: $e');
    }

    await refresh();
    // Anything left over from a previous run (queued visits, unresolved jobs)
    // gets picked back up immediately rather than waiting for the periodic task.
    if (unsettledCount > 0) {
      await SyncScheduler.requestSync();
      _startWatching();
    }
  }

  Future<void> _loadFromCache() async {
    _landmarks = await _db.getLandmarks();
    _visits = await _db.getVisits();
    _lastSync = await _db.lastSync;
  }

  /// Re-reads local state only. Cheap, no network — this is how the UI notices
  /// work the background isolate has committed.
  ///
  /// Non-throwing: this runs on a repeating timer, so one failure must not turn
  /// into an unhandled error every two seconds for the rest of the session.
  Future<void> reloadFromCache() async {
    try {
      await _loadFromCache();
    } catch (e) {
      debugPrint('[repo] cache reload failed: $e');
      return;
    }
    notifyListeners();
  }

  /// Pulls a fresh landmark list from the API into the cache.
  ///
  /// Never throws. It is wired straight to RefreshIndicator callbacks and to
  /// the connectivity listener, and an escaping exception in either place is an
  /// unhandled async error that the user would only see as a frozen spinner.
  Future<void> refresh() async {
    if (_refreshing) return;
    _refreshing = true;
    _lastError = null;
    notifyListeners();

    try {
      final fresh = await _api.getLandmarks();
      await _db.replaceLandmarks(fresh);
      _online = true;
      await _loadFromCache();
    } on ApiException catch (e) {
      _lastError = e.message;
      // Only a transport failure means we are offline; a 403 means the server
      // answered us perfectly well and did not like the key.
      if (e.statusCode == 0) _online = false;
    } catch (e) {
      // Storage failures land here. The cached rows already in memory stay on
      // screen, so the app degrades to "stale but usable" rather than blank.
      _lastError = 'Could not update local data: $e';
    } finally {
      _refreshing = false;
      notifyListeners();
    }
  }

  /// Clears the surfaced error after the user acknowledges the banner.
  void dismissError() {
    if (_lastError == null) return;
    _lastError = null;
    notifyListeners();
  }

  // -------------------------------------------------------------------- visit

  /// Records a visit to [landmark] from the device's current position.
  ///
  /// The row is written locally *first* and always: whether the network is up
  /// decides only how fast it gets sent, never whether the tap was registered.
  /// The actual send and the job polling both belong to the WorkManager worker
  /// (requirement 10), so this returns as soon as the row is durable.
  Future<Visit> visitLandmark(Landmark landmark) async {
    final pos = await _location.current();

    final localId = await _db.insertVisit(
      Visit(
        localId: 0,
        landmarkId: landmark.id,
        landmarkTitle: landmark.title,
        userLat: pos.latitude,
        userLon: pos.longitude,
        createdAt: DateTime.now(),
        status: VisitStatus.queued,
      ),
    );

    await reloadFromCache();
    // Ask for a pass right away; WorkManager holds it until there is a network.
    await SyncScheduler.requestSync(delay: const Duration(seconds: 1));
    _startWatching();

    // The row was just inserted, so the lookup will normally hit. Falling back
    // to a reconstructed Visit rather than `_visits.first` avoids a StateError
    // on an empty list and never hands the caller somebody else's visit.
    return _visits.where((v) => v.localId == localId).firstOrNull ??
        Visit(
          localId: localId,
          landmarkId: landmark.id,
          landmarkTitle: landmark.title,
          userLat: pos.latitude,
          userLon: pos.longitude,
          createdAt: DateTime.now(),
          status: VisitStatus.queued,
        );
  }

  /// While anything is unsettled, re-read the database periodically so results
  /// the background isolate writes appear without the user pulling to refresh.
  ///
  /// This is a *local* read, not a network poll — the get_job_status calls stay
  /// in the worker where the assignment requires them.
  void _startWatching() {
    _watch?.cancel();
    var ticks = 0;
    _watch = Timer.periodic(const Duration(seconds: 2), (t) async {
      ticks++;
      await reloadFromCache();

      if (unsettledCount == 0) {
        t.cancel();
        _watch = null;
        // Scores move once visits land, so pick up the server's new numbers.
        await refresh();
        return;
      }

      // Give up watching after two minutes. A visit that is still unsettled by
      // then is waiting on connectivity or a long backoff, and re-reading the
      // database every two seconds for the rest of the session would rebuild
      // the whole tree — map markers included — for no benefit. The worker
      // keeps going regardless, and onResumed() picks the watch back up.
      if (ticks >= 60) {
        t.cancel();
        _watch = null;
      }
    });
  }

  /// Called when the app comes back to the foreground. Driven by a lifecycle
  /// callback that cannot await it, so it swallows its own failures.
  Future<void> onResumed() async {
    try {
      _online = await _checkOnline();
      await reloadFromCache();
      if (unsettledCount > 0) {
        _startWatching();
        await SyncScheduler.requestSync(delay: const Duration(seconds: 1));
      }
    } catch (e) {
      debugPrint('[repo] resume handling failed: $e');
    }
  }

  // ------------------------------------------------------------- manage lists

  /// Creates a landmark, then refreshes so the new row arrives with the
  /// server-computed score rather than a guess.
  Future<void> addLandmark({
    required String title,
    required double lat,
    required double lon,
    File? image,
  }) async {
    await _api.createLandmark(title: title, lat: lat, lon: lon, image: image);
    await refresh();
  }

  /// Soft delete. Hidden locally straight away so the list reacts instantly,
  /// then reconciled against the server (requirement 7).
  Future<void> deleteLandmark(Landmark landmark) async {
    await _api.deleteLandmark(landmark.id);
    await _db.markLandmarkInactive(landmark.id, landmark.title);
    await reloadFromCache();
    await refresh();
  }

  Future<void> restoreLandmark(int id) async {
    await _api.restoreLandmark(id);
    await _db.clearDeletedRecord(id);
    await refresh();
  }

  /// What this device has soft-deleted, so the Restore action has something to
  /// act on — the API stops listing these entirely.
  Future<List<({int id, String title, DateTime deletedAt})>> deletedLandmarks() =>
      _db.getDeletedLandmarks();

  /// Current GPS position, for pre-filling the add form.
  Future<({double lat, double lon})> currentPosition() async {
    final p = await _location.current();
    return (lat: p.latitude, lon: p.longitude);
  }

  // ------------------------------------------------------------- connectivity

  Future<bool> _checkOnline() async {
    final r = await Connectivity().checkConnectivity();
    return !r.contains(ConnectivityResult.none);
  }

  /// Stream callbacks cannot be awaited by anyone, so nothing here may throw.
  Future<void> _onConnectivity(List<ConnectivityResult> results) async {
    final nowOnline = !results.contains(ConnectivityResult.none);
    final cameBack = nowOnline && !_online;
    _online = nowOnline;
    notifyListeners();

    if (!cameBack) return;
    try {
      // Connection returned: drain the queue and re-sync the cache.
      await SyncScheduler.requestSync(delay: const Duration(seconds: 1));
      if (unsettledCount > 0) _startWatching();
      await refresh();
    } catch (e) {
      debugPrint('[repo] reconnect handling failed: $e');
    }
  }

  /// Runs a sync pass on this isolate. Used by pull-to-refresh on the Activity
  /// screen so the user has a manual escape hatch if WorkManager is being
  /// throttled by the OS; normal operation still goes through the worker.
  ///
  /// Also non-throwing: it backs a RefreshIndicator.
  Future<void> syncNow() async {
    try {
      await _engine.runOnce();
      await reloadFromCache();
    } catch (e) {
      _lastError = 'Sync failed: $e';
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _watch?.cancel();
    _connSub?.cancel();
    _api.close();
    super.dispose();
  }
}

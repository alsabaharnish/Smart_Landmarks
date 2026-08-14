import 'landmark.dart' show asDouble, asInt;

/// Lifecycle of a visit as this app sees it.
///
/// Requirements 8 (queue visits offline, sync later) and 10 (poll the async
/// job with WorkManager) are two halves of the same journey, so one row walks
/// through both: it starts [queued] with no job id, becomes [pending] once the
/// server accepts it, and settles at [done] or [failed].
enum VisitStatus {
  /// Created locally, not yet accepted by the server — the offline queue.
  queued,

  /// Server returned a job_id; we are polling get_job_status for the distance.
  pending,

  /// Job resolved and [Visit.distance] is populated.
  done,

  /// Server reported failure, or we exhausted our retry budget.
  failed;

  static VisitStatus parse(Object? v) => VisitStatus.values.firstWhere(
    (s) => s.name == v?.toString(),
    orElse: () => VisitStatus.queued,
  );
}

/// A single visit attempt, stored locally so history survives restarts and
/// works offline (requirement 5 + 8).
class Visit {
  /// Local autoincrement id. This is *not* the server's job_id.
  final int localId;
  final int landmarkId;

  /// Denormalised so the Activity screen still shows a name if the landmark is
  /// soft-deleted server-side (requirement 7: don't crash when data changes).
  final String landmarkTitle;
  final double userLat;
  final double userLon;
  final DateTime createdAt;
  final VisitStatus status;
  final int? jobId;

  /// Metres, from the resolved job.
  final double? distance;
  final String? error;

  /// How many times the worker has tried to advance this row; drives backoff.
  final int attempts;

  const Visit({
    required this.localId,
    required this.landmarkId,
    required this.landmarkTitle,
    required this.userLat,
    required this.userLon,
    required this.createdAt,
    required this.status,
    this.jobId,
    this.distance,
    this.error,
    this.attempts = 0,
  });

  bool get isSettled =>
      status == VisitStatus.done || status == VisitStatus.failed;

  Map<String, Object?> toDbMap() => {
    if (localId > 0) 'local_id': localId,
    'landmark_id': landmarkId,
    'landmark_title': landmarkTitle,
    'user_lat': userLat,
    'user_lon': userLon,
    'created_at': createdAt.millisecondsSinceEpoch,
    'status': status.name,
    'job_id': jobId,
    'distance': distance,
    'error': error,
    'attempts': attempts,
  };

  factory Visit.fromDbMap(Map<String, Object?> row) => Visit(
    localId: asInt(row['local_id']) ?? 0,
    landmarkId: asInt(row['landmark_id']) ?? 0,
    landmarkTitle: (row['landmark_title'] ?? '').toString(),
    userLat: asDouble(row['user_lat']) ?? 0,
    userLon: asDouble(row['user_lon']) ?? 0,
    createdAt: DateTime.fromMillisecondsSinceEpoch(
      asInt(row['created_at']) ?? 0,
    ),
    status: VisitStatus.parse(row['status']),
    jobId: asInt(row['job_id']),
    distance: asDouble(row['distance']),
    error: row['error']?.toString(),
    attempts: asInt(row['attempts']) ?? 0,
  );
}

import 'landmark.dart' show asDouble, asInt;

/// One poll of `get_job_status`.
///
/// `visit_landmark` only queues the work and hands back `{job_id, status}` —
/// the distance shows up later, on a `get_job_status` response whose status has
/// flipped to `done`. Anything that is not `done` or `failed` is treated as
/// still in flight so an unexpected status string keeps polling rather than
/// silently resolving to "success with no distance".
class VisitJob {
  final int jobId;
  final String status;
  final double? distance;
  final String? error;

  const VisitJob({
    required this.jobId,
    required this.status,
    this.distance,
    this.error,
  });

  bool get isDone => status == 'done';
  bool get isFailed => status == 'failed';
  bool get isPending => !isDone && !isFailed;

  factory VisitJob.fromJson(Map<String, dynamic> json) => VisitJob(
    jobId: asInt(json['job_id']) ?? 0,
    status: (json['status'] ?? 'pending').toString(),
    distance: asDouble(json['distance']),
    error: json['error']?.toString(),
  );
}

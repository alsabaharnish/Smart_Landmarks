/// Central place for the two things that are per-student / per-deployment.
///
/// The exam key is a plain constant on purpose: the assignment says the key is
/// issued per student and is valid for one semester only, so there is nothing
/// to protect here and keeping it in one file makes it trivial to swap.
class Config {
  Config._();

  /// Faculty-provided backend. We are not allowed to build or modify our own.
  static const String baseUrl = 'https://labs.anontech.info/cse489/exm3';

  /// The single script that routes by `action`.
  static const String apiPath = '/api.php';

  /// Student key sent as `?key=` on every single request.
  static const String apiKey = '23101437';

  /// Bangladesh, for the initial map camera (requirement 2).
  static const double bdCenterLat = 23.6850;
  static const double bdCenterLon = 90.3563;
  static const double bdInitialZoom = 6.7;

  /// Polling schedule for the async visit job. WorkManager clamps one-off
  /// delays fairly loosely, so these are "no sooner than" hints; the worker
  /// re-arms itself with the next value until the job resolves or we give up.
  static const List<Duration> pollBackoff = [
    Duration(seconds: 5),
    Duration(seconds: 10),
    Duration(seconds: 20),
    Duration(seconds: 45),
    Duration(minutes: 2),
    Duration(minutes: 5),
    Duration(minutes: 15),
  ];

  /// After this many failed attempts a visit stops being retried and is shown
  /// to the user as failed, so a permanently broken row cannot loop forever.
  static const int maxAttempts = 12;
}

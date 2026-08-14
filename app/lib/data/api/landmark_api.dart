import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../core/config.dart';
import '../../models/landmark.dart';
import '../../models/visit_job.dart';

/// Anything the backend told us it did not like, carrying the HTTP status so
/// callers can distinguish "retry later" from "never going to work".
class ApiException implements Exception {
  final int statusCode;
  final String message;

  ApiException(this.statusCode, this.message);

  /// 403 invalid_or_expired_key. Retrying will not help — the key is wrong.
  bool get isAuthError => statusCode == 403;

  /// The job (or landmark) does not exist for this key. Also terminal.
  bool get isNotFound => statusCode == 404;

  /// Transport-level trouble, i.e. worth trying again once we have signal.
  bool get isTransient => statusCode == 0 || statusCode >= 500;

  @override
  String toString() => message;
}

/// Thin, typed wrapper over the single `api.php` script.
///
/// Every action goes through [_uri] so the `key` query parameter can never be
/// forgotten — a missing key makes *every* endpoint return 403.
class LandmarkApi {
  final http.Client _client;
  final Duration timeout;

  LandmarkApi({http.Client? client, this.timeout = const Duration(seconds: 20)})
    : _client = client ?? http.Client();

  Uri _uri(String action, [Map<String, String>? extra]) =>
      Uri.parse('${Config.baseUrl}${Config.apiPath}').replace(
        queryParameters: {
          'action': action,
          'key': Config.apiKey,
          ...?extra,
        },
      );

  /// Decodes a response, turning documented error payloads into [ApiException].
  dynamic _decode(http.Response res) {
    dynamic body;
    try {
      body = jsonDecode(res.body);
    } catch (_) {
      // A PHP notice or an HTML error page — surface the status, not a crash.
      throw ApiException(
        res.statusCode,
        res.statusCode == 200
            ? 'Server sent a response the app could not read.'
            : 'Server error (HTTP ${res.statusCode}).',
      );
    }

    if (res.statusCode != 200) {
      final err = body is Map ? body['error']?.toString() : null;
      throw ApiException(res.statusCode, _humanise(res.statusCode, err));
    }
    if (body is Map && body['error'] != null) {
      throw ApiException(res.statusCode, _humanise(res.statusCode, '${body['error']}'));
    }
    return body;
  }

  String _humanise(int status, String? code) {
    switch (code) {
      case 'invalid_or_expired_key':
        return 'API key rejected (403). Check Config.apiKey — it is issued per '
            'student and expires at the end of the semester.';
      case 'job_not_found':
        return 'That visit job no longer exists on the server (404).';
      default:
        if (status == 404) return 'Not found (404).';
        if (status == 400) return 'The request was missing required fields (400).';
        return code ?? 'Request failed (HTTP $status).';
    }
  }

  /// Wraps socket/timeout failures as transient so the caller can queue instead
  /// of showing a hard error.
  Future<T> _guard<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on ApiException {
      rethrow;
    } on SocketException {
      throw ApiException(0, 'No internet connection.');
    } on HttpException {
      throw ApiException(0, 'Network error while talking to the server.');
    } catch (e) {
      if (e is FormatException) {
        throw ApiException(0, 'Malformed response from server.');
      }
      throw ApiException(0, 'Network error: $e');
    }
  }

  /// GET ?action=get_landmarks — every active (non-deleted) landmark.
  Future<List<Landmark>> getLandmarks() => _guard(() async {
    final res = await _client.get(_uri('get_landmarks')).timeout(timeout);
    final body = _decode(res);
    if (body is! List) return const [];
    return body
        .whereType<Map>()
        .map((m) => Landmark.fromJson(Map<String, dynamic>.from(m)))
        // Requirement 7: soft-deleted rows must never reach the UI, even if the
        // server ever starts including them.
        .where((l) => l.isActive)
        .toList();
  });

  /// POST ?action=visit_landmark — queues the visit, returns a job to poll.
  /// The body must be JSON here (unlike create_landmark).
  Future<VisitJob> visitLandmark({
    required int landmarkId,
    required double userLat,
    required double userLon,
  }) => _guard(() async {
    final res = await _client
        .post(
          _uri('visit_landmark'),
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({
            'landmark_id': landmarkId,
            'user_lat': userLat,
            'user_lon': userLon,
          }),
        )
        .timeout(timeout);
    return VisitJob.fromJson(Map<String, dynamic>.from(_decode(res) as Map));
  });

  /// GET ?action=get_job_status — poll until `status` is `done`.
  Future<VisitJob> getJobStatus(int jobId) => _guard(() async {
    final res = await _client
        .get(_uri('get_job_status', {'job_id': '$jobId'}))
        .timeout(timeout);
    return VisitJob.fromJson(Map<String, dynamic>.from(_decode(res) as Map));
  });

  /// POST ?action=create_landmark as **multipart/form-data**.
  ///
  /// This is the documented "most common mistake": the PHP side reads the file
  /// out of `$_FILES`, which is empty for a raw JSON body, so the upload has to
  /// be a real multipart request even when there is no image attached.
  Future<int> createLandmark({
    required String title,
    required double lat,
    required double lon,
    File? image,
  }) => _guard(() async {
    final req = http.MultipartRequest('POST', _uri('create_landmark'))
      ..fields['title'] = title
      ..fields['lat'] = '$lat'
      ..fields['lon'] = '$lon';

    if (image != null) {
      req.files.add(await http.MultipartFile.fromPath('image', image.path));
    }

    final streamed = await req.send().timeout(timeout);
    final res = await http.Response.fromStream(streamed);
    final body = _decode(res);
    // The server returns the new id as a *string*, e.g. {"id":"40"}.
    return asInt(body is Map ? body['id'] : null) ?? 0;
  });

  /// POST ?action=delete_landmark — soft delete, form-urlencoded body.
  Future<void> deleteLandmark(int id) => _guard(() async {
    final res = await _client
        .post(_uri('delete_landmark'), body: {'id': '$id'})
        .timeout(timeout);
    _decode(res);
  });

  /// POST ?action=restore_landmark — undo a soft delete.
  Future<void> restoreLandmark(int id) => _guard(() async {
    final res = await _client
        .post(_uri('restore_landmark'), body: {'id': '$id'})
        .timeout(timeout);
    _decode(res);
  });

  void close() => _client.close();
}

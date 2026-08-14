// Pure-Dart unit tests (no Flutter widgets, no Android SDK needed) for
// the JSON parsing logic, since this is the part most likely to break
// silently against "dynamic data" from the real API (requirement #1).
//
// Run with: flutter test
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_landmarks/models/landmark.dart';
import 'package:smart_landmarks/models/visit_job.dart';

void main() {
  group('Landmark.fromJson', () {
    test('parses a well-formed record', () {
      final l = Landmark.fromJson({
        'id': 3,
        'title': "Saint Martin's Island",
        'lat': 20.6229,
        'lon': 92.322,
        'image': 'uploads/1786430640_5629.jpg',
        'is_active': 1,
        'visit_count': 4,
        'avg_distance': 812.35,
        'score': 27.8,
      });
      expect(l.id, 3);
      expect(l.title, "Saint Martin's Island");
      expect(l.isActive, true);
      expect(l.imageUrl, contains('uploads/1786430640_5629.jpg'));
    });

    test('tolerates numbers arriving as strings', () {
      final l = Landmark.fromJson({
        'id': '5',
        'title': 'Test',
        'lat': '23.7',
        'lon': '90.4',
        'image': null,
        'is_active': '1',
        'visit_count': '2',
        'avg_distance': '10.5',
        'score': '3.2',
      });
      expect(l.id, 5);
      expect(l.lat, 23.7);
      expect(l.isActive, true);
      expect(l.imageUrl, isNull);
    });

    test('does not crash on missing optional fields', () {
      final l = Landmark.fromJson({'id': 1, 'title': 'X', 'lat': 1.0, 'lon': 1.0});
      expect(l.score, 0.0);
      expect(l.visitCount, 0);
    });
  });

  group('VisitJob.fromJson', () {
    test('parses pending', () {
      final job = VisitJob.fromJson({'job_id': 42, 'status': 'pending'});
      expect(job.isPending, true);
      expect(job.distance, isNull);
    });

    test('parses done with distance', () {
      final job = VisitJob.fromJson({'job_id': 42, 'status': 'done', 'distance': 123.45});
      expect(job.isDone, true);
      expect(job.distance, 123.45);
    });

    test('parses failed with error', () {
      final job = VisitJob.fromJson({'job_id': 42, 'status': 'failed', 'error': 'landmark not found'});
      expect(job.isFailed, true);
      expect(job.error, 'landmark not found');
    });
  });
}

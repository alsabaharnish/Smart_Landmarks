import '../core/config.dart';

/// Parses whatever the API hands us into something the UI can trust.
///
/// The live API is loose about types — `create_landmark` returns `{"id":"40"}`
/// (a string), `image` is sometimes `""` rather than null, and the numeric
/// fields have come back as both numbers and strings. Requirement 1 says
/// "handle dynamic data correctly", so every field goes through a coercing
/// helper instead of a raw cast that would throw at runtime.
class Landmark {
  final int id;
  final String title;
  final double lat;
  final double lon;

  /// Server-relative path such as `uploads/1786430640_9619.jpg`, or null when
  /// the landmark has no image.
  final String? image;
  final bool isActive;
  final int visitCount;
  final double avgDistance;
  final double score;

  const Landmark({
    required this.id,
    required this.title,
    required this.lat,
    required this.lon,
    this.image,
    this.isActive = true,
    this.visitCount = 0,
    this.avgDistance = 0,
    this.score = 0,
  });

  /// Absolute URL for the image, or null when there is nothing to show.
  String? get imageUrl {
    final path = image;
    if (path == null || path.trim().isEmpty) return null;
    if (path.startsWith('http://') || path.startsWith('https://')) return path;
    final clean = path.startsWith('/') ? path.substring(1) : path;
    return '${Config.baseUrl}/$clean';
  }

  factory Landmark.fromJson(Map<String, dynamic> json) => Landmark(
    id: asInt(json['id']) ?? 0,
    title: (json['title'] ?? '').toString(),
    lat: asDouble(json['lat']) ?? 0,
    lon: asDouble(json['lon']) ?? 0,
    image: json['image']?.toString(),
    isActive: asBool(json['is_active'], defaultValue: true),
    visitCount: asInt(json['visit_count']) ?? 0,
    avgDistance: asDouble(json['avg_distance']) ?? 0,
    score: asDouble(json['score']) ?? 0,
  );

  /// Column names match the sqflite schema in AppDatabase.
  Map<String, Object?> toDbMap() => {
    'id': id,
    'title': title,
    'lat': lat,
    'lon': lon,
    'image': image,
    'is_active': isActive ? 1 : 0,
    'visit_count': visitCount,
    'avg_distance': avgDistance,
    'score': score,
  };

  factory Landmark.fromDbMap(Map<String, Object?> row) => Landmark.fromJson({
    'id': row['id'],
    'title': row['title'],
    'lat': row['lat'],
    'lon': row['lon'],
    'image': row['image'],
    'is_active': row['is_active'],
    'visit_count': row['visit_count'],
    'avg_distance': row['avg_distance'],
    'score': row['score'],
  });
}

/// Accepts int, double, numeric string, or null.
int? asInt(Object? v) {
  if (v == null) return null;
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(v.toString().trim()) ??
      double.tryParse(v.toString().trim())?.toInt();
}

/// Accepts num, numeric string, or null.
double? asDouble(Object? v) {
  if (v == null) return null;
  if (v is num) return v.toDouble();
  return double.tryParse(v.toString().trim());
}

/// The server sends `is_active` as 1/0, but has also been seen as "1"/true.
bool asBool(Object? v, {bool defaultValue = false}) {
  if (v == null) return defaultValue;
  if (v is bool) return v;
  final s = v.toString().trim().toLowerCase();
  if (s == '1' || s == 'true' || s == 'yes') return true;
  if (s == '0' || s == 'false' || s == 'no' || s.isEmpty) return false;
  return defaultValue;
}

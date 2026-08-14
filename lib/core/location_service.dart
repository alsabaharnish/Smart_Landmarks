import 'package:geolocator/geolocator.dart';

/// Raised when we cannot get a fix, with a message that is safe to show a user.
class LocationException implements Exception {
  final String message;

  /// True when the only way forward is the system settings screen.
  final bool needsSettings;

  LocationException(this.message, {this.needsSettings = false});

  @override
  String toString() => message;
}

/// GPS access for the visit flow (requirement 3) and the add-landmark form
/// (requirement 6).
class LocationService {
  /// Returns the device's current position, asking for permission if needed.
  ///
  /// Falls back to the last known fix when a fresh one times out — indoors on a
  /// real phone that is the difference between a working demo and a spinner,
  /// and the API only needs a rough point to measure distance from.
  ///
  /// The whole sequence carries a hard deadline, not just the GPS read. Each
  /// step here is a platform-channel call into Play Services, and when the
  /// device is busy those can stall without ever returning or throwing —
  /// leaving the caller's "getting your location…" spinner up forever with no
  /// way back. A caller must always get an answer, even if it is a failure.
  Future<Position> current({
    Duration timeout = const Duration(seconds: 12),
  }) {
    return _current(timeout).timeout(
      timeout + const Duration(seconds: 8),
      onTimeout: () async {
        final last = await Geolocator.getLastKnownPosition().timeout(
          const Duration(seconds: 3),
          onTimeout: () => null,
        );
        if (last != null) return last;
        throw LocationException(
          'Timed out waiting for a location. Check that GPS is on and try '
          'again.',
        );
      },
    );
  }

  Future<Position> _current(Duration timeout) async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      throw LocationException(
        'Location services are turned off. Enable GPS and try again.',
        needsSettings: true,
      );
    }

    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied) {
      throw LocationException('Location permission was denied.');
    }
    if (permission == LocationPermission.deniedForever) {
      throw LocationException(
        'Location permission is permanently denied. Grant it in Settings.',
        needsSettings: true,
      );
    }

    try {
      return await Geolocator.getCurrentPosition(
        locationSettings: LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: timeout,
        ),
      );
    } catch (e) {
      final last = await Geolocator.getLastKnownPosition();
      if (last != null) return last;
      throw LocationException('Could not get a GPS fix. Try again outdoors.');
    }
  }

  Future<void> openSettings() => Geolocator.openLocationSettings();
}

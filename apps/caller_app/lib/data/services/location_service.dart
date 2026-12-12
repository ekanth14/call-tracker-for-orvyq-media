import 'package:geolocator/geolocator.dart';

/// A single GPS reading captured at a check-in moment.
class LocationFix {
  final double latitude;
  final double longitude;
  final double? accuracyM;
  final bool isMocked;
  final DateTime capturedAt;

  const LocationFix({
    required this.latitude,
    required this.longitude,
    this.accuracyM,
    this.isMocked = false,
    required this.capturedAt,
  });
}

enum LocationFailure { serviceDisabled, permissionDenied, unavailable }

class LocationResult {
  final LocationFix? fix;
  final LocationFailure? failure;

  const LocationResult.ok(LocationFix this.fix) : failure = null;
  const LocationResult.failed(LocationFailure this.failure) : fix = null;

  bool get isOk => fix != null;

  String? get userMessage {
    switch (failure) {
      case LocationFailure.serviceDisabled:
        return 'Location is turned off on this phone. Turn it on so your '
            'shift check-in can be recorded.';
      case LocationFailure.permissionDenied:
        return 'Location permission was denied, so your check-in location '
            'was not recorded.';
      case LocationFailure.unavailable:
        return 'Could not get a GPS fix. Your check-in location was not '
            'recorded.';
      case null:
        return null;
    }
  }
}

/// One-shot, foreground-only location capture.
///
/// Only called at clock-in and when a post-call dialog is submitted, i.e. while
/// the caller is on duty and using the app. There is no background or
/// continuous tracking.
class LocationService {
  Future<LocationResult> getCurrentFix() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        return const LocationResult.failed(LocationFailure.serviceDisabled);
      }

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        return const LocationResult.failed(LocationFailure.permissionDenied);
      }

      Position? position;
      try {
        position = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 12),
          ),
        );
      } catch (_) {
        // Timed out: fall back to the last known fix if it is recent.
        final last = await Geolocator.getLastKnownPosition();
        if (last != null &&
            DateTime.now().difference(last.timestamp).inMinutes < 5) {
          position = last;
        }
      }

      if (position == null) {
        return const LocationResult.failed(LocationFailure.unavailable);
      }

      return LocationResult.ok(
        LocationFix(
          latitude: position.latitude,
          longitude: position.longitude,
          accuracyM: position.accuracy,
          isMocked: position.isMocked,
          capturedAt: DateTime.now().toUtc(),
        ),
      );
    } catch (_) {
      return const LocationResult.failed(LocationFailure.unavailable);
    }
  }
}

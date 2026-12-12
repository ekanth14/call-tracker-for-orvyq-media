import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import 'location_service.dart';

/// A source of continuous position updates used only while a caller is on duty.
///
/// Abstracted behind an interface so tests can feed a fake stream without a
/// real GPS radio or platform foreground service.
abstract class PositionSource {
  /// Emits a [LocationFix] for every position update until the subscription is
  /// cancelled. Implementations own any platform foreground-service lifecycle.
  Stream<LocationFix> positions();
}

/// Real geolocator-backed source.
///
/// On Android the stream runs inside a geolocator-managed foreground service
/// with a persistent, user-visible notification, so the caller can always see
/// that their location is being shared. The service (and this notification)
/// exist only while the subscription is active — i.e. only between clock-in and
/// clock-out.
class GeolocatorPositionSource implements PositionSource {
  const GeolocatorPositionSource();

  /// Minimum distance (metres) a caller must move before a new update fires.
  static const int distanceFilterM = 25;

  /// Desired interval between active location updates.
  static const Duration interval = Duration(seconds: 20);

  @override
  Stream<LocationFix> positions() {
    return Geolocator.getPositionStream(locationSettings: _settings()).map(
      (p) => LocationFix(
        latitude: p.latitude,
        longitude: p.longitude,
        accuracyM: p.accuracy,
        isMocked: p.isMocked,
        capturedAt: DateTime.now().toUtc(),
      ),
    );
  }

  LocationSettings _settings() {
    if (defaultTargetPlatform == TargetPlatform.android) {
      return AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: distanceFilterM,
        intervalDuration: interval,
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: 'Zion Call Tracker — on duty',
          notificationText:
              'Sharing your location with your manager while you are clocked in.',
          notificationChannelName: 'On-duty location sharing',
          enableWakeLock: true,
          setOngoing: true,
        ),
      );
    }
    return const LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: distanceFilterM,
    );
  }
}

/// Uploads a single live-location ping. Returns true on success. Must never
/// throw: a live ping is best-effort and a failure is simply skipped (never
/// queued — a stale point replayed minutes later would mislead the map).
typedef LiveLocationUploader = Future<bool> Function(LocationFix fix);

/// Streams a caller's location to the server while a shift is active.
///
/// The lifecycle is tied to the work session: [start] on clock-in, [stop] on
/// clock-out and on dispose. Nothing is captured while stopped, so there is no
/// off-duty tracking and no background tracking after clock-out.
class LiveLocationSharer {
  LiveLocationSharer({
    required LiveLocationUploader uploader,
    PositionSource? source,
    Duration minUploadInterval = const Duration(seconds: 25),
  })  : _uploader = uploader,
        _source = source ?? const GeolocatorPositionSource(),
        _minUploadInterval = minUploadInterval;

  final LiveLocationUploader _uploader;
  final PositionSource _source;

  /// Client-side floor on how often a ping is uploaded. Backs up the server's
  /// own throttle so a chatty stream (small distanceFilter, fast interval)
  /// cannot flood the network.
  final Duration _minUploadInterval;

  StreamSubscription<LocationFix>? _sub;
  DateTime? _lastUploadAt;
  bool _uploading = false;
  bool _running = false;

  bool get isRunning => _running;

  /// Begins streaming on-duty location. Safe to call repeatedly; a call while
  /// already running is ignored. Best-effort: if the stream errors (permission
  /// revoked, service killed) it stops quietly and the caller still works.
  void start() {
    if (_running) return;
    _running = true;
    _lastUploadAt = null;
    try {
      _sub = _source.positions().listen(
            _onFix,
            onError: (_) {},
            cancelOnError: false,
          );
    } catch (_) {
      _running = false;
    }
  }

  Future<void> _onFix(LocationFix fix) async {
    if (!_running) return;
    final now = DateTime.now();
    if (_lastUploadAt != null &&
        now.difference(_lastUploadAt!) < _minUploadInterval) {
      return;
    }
    if (_uploading) return;
    _uploading = true;
    try {
      final ok = await _uploader(fix);
      if (ok) _lastUploadAt = now;
    } catch (_) {
      // best-effort — drop this ping
    } finally {
      _uploading = false;
    }
  }

  /// Stops streaming and tears down the foreground service. Idempotent.
  Future<void> stop() async {
    _running = false;
    final sub = _sub;
    _sub = null;
    _lastUploadAt = null;
    await sub?.cancel();
  }
}

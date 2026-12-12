import 'dart:async';

import 'package:caller_app/data/services/live_location_service.dart';
import 'package:caller_app/data/services/location_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// A fake on-duty position source driven by the test.
class _FakeSource implements PositionSource {
  final StreamController<LocationFix> controller =
      StreamController<LocationFix>.broadcast();
  int subscriptions = 0;

  @override
  Stream<LocationFix> positions() {
    subscriptions++;
    return controller.stream;
  }
}

LocationFix _fix(double lat) => LocationFix(
      latitude: lat,
      longitude: 2.0,
      accuracyM: 5.0,
      capturedAt: DateTime.now().toUtc(),
    );

void main() {
  group('LiveLocationSharer', () {
    test('uploads each fix when the throttle interval is zero', () async {
      final uploaded = <double>[];
      final source = _FakeSource();
      final sharer = LiveLocationSharer(
        source: source,
        minUploadInterval: Duration.zero,
        uploader: (f) async {
          uploaded.add(f.latitude);
          return true;
        },
      );

      sharer.start();
      source.controller.add(_fix(1));
      await pumpEventQueue();
      source.controller.add(_fix(2));
      await pumpEventQueue();

      expect(uploaded, [1, 2]);
      await sharer.stop();
    });

    test('throttles a burst to a single upload within the min interval',
        () async {
      final uploaded = <double>[];
      final source = _FakeSource();
      final sharer = LiveLocationSharer(
        source: source,
        minUploadInterval: const Duration(minutes: 5),
        uploader: (f) async {
          uploaded.add(f.latitude);
          return true;
        },
      );

      sharer.start();
      source.controller.add(_fix(1));
      await pumpEventQueue();
      source.controller.add(_fix(2));
      await pumpEventQueue();
      source.controller.add(_fix(3));
      await pumpEventQueue();

      expect(uploaded, [1]); // only the first ping in the window
      await sharer.stop();
    });

    test('a failed upload does not open the throttle window', () async {
      var succeed = false;
      final uploaded = <double>[];
      final source = _FakeSource();
      final sharer = LiveLocationSharer(
        source: source,
        minUploadInterval: const Duration(minutes: 5),
        uploader: (f) async {
          uploaded.add(f.latitude);
          return succeed;
        },
      );

      sharer.start();
      source.controller.add(_fix(1)); // fails → window not started
      await pumpEventQueue();
      succeed = true;
      source.controller.add(_fix(2)); // retries despite being within 5 min
      await pumpEventQueue();

      expect(uploaded, [1, 2]);
      await sharer.stop();
    });

    test('stop ends sharing and ignores later fixes', () async {
      final uploaded = <double>[];
      final source = _FakeSource();
      final sharer = LiveLocationSharer(
        source: source,
        minUploadInterval: Duration.zero,
        uploader: (f) async {
          uploaded.add(f.latitude);
          return true;
        },
      );

      sharer.start();
      expect(sharer.isRunning, true);
      source.controller.add(_fix(1));
      await pumpEventQueue();

      await sharer.stop();
      expect(sharer.isRunning, false);

      source.controller.add(_fix(2)); // after clock-out — never shared
      await pumpEventQueue();

      expect(uploaded, [1]);
    });

    test('start is idempotent — only one subscription/foreground service',
        () async {
      final source = _FakeSource();
      final sharer = LiveLocationSharer(
        source: source,
        minUploadInterval: Duration.zero,
        uploader: (f) async => true,
      );

      sharer.start();
      sharer.start();

      expect(source.subscriptions, 1);
      await sharer.stop();
    });

    test('can be restarted for a new shift after being stopped', () async {
      final source1 = _FakeSource();
      final uploaded = <double>[];
      Future<bool> upload(LocationFix f) async {
        uploaded.add(f.latitude);
        return true;
      }

      final sharer = LiveLocationSharer(
        source: source1,
        minUploadInterval: Duration.zero,
        uploader: upload,
      );

      sharer.start();
      source1.controller.add(_fix(1));
      await pumpEventQueue();
      await sharer.stop();

      // A new shift: start again and confirm it streams once more.
      sharer.start();
      expect(sharer.isRunning, true);
      source1.controller.add(_fix(2));
      await pumpEventQueue();

      expect(uploaded, [1, 2]);
      await sharer.stop();
    });
  });
}

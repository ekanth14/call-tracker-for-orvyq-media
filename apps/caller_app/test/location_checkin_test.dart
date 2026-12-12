import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:caller_app/data/models/lead_model.dart';
import 'package:caller_app/data/models/reason_model.dart';
import 'package:caller_app/data/repositories/calling_repository.dart';
import 'package:caller_app/data/repositories/lead_repository.dart';
import 'package:caller_app/data/repositories/reason_repository.dart';
import 'package:caller_app/data/services/background_sync_service.dart';
import 'package:caller_app/data/services/call_launcher_service.dart';
import 'package:caller_app/data/services/call_log_service.dart';
import 'package:caller_app/data/services/live_location_service.dart';
import 'package:caller_app/data/services/location_service.dart';
import 'package:caller_app/data/services/storage_service.dart';
import 'package:caller_app/ui/view_models/calling_view_model.dart';

/// Records every location check-in the view model asks for.
class RecordingCallingRepository extends CallingRepository {
  final List<({String kind, String? attemptId})> checkIns = [];
  LocationFailure? nextFailure;

  RecordingCallingRepository(StorageService storage)
      : super(SupabaseClient('https://mock.supabase.co', 'anon-key'), storage);

  @override
  String get deviceId => 'test-device-uuid';

  @override
  Future<LocationFailure?> recordLocationCheckIn({
    required String kind,
    String? dialAttemptId,
  }) async {
    checkIns.add((kind: kind, attemptId: dialAttemptId));
    return nextFailure;
  }

  @override
  Future<Map<String, dynamic>> clockIn() async =>
      {'success': true, 'session_id': 'session-1'};

  @override
  Future<Map<String, dynamic>> clockOut({String? sessionId}) async =>
      {'success': true};

  /// Lets a test flip what the authoritative status refresh reports (e.g. so a
  /// clock-out re-fetch agrees the caller is off duty).
  bool statusClockedIn = true;

  @override
  Future<Map<String, dynamic>> getCallerWorkStatus() async => {
        'is_clocked_in': statusClockedIn,
        'current_session_id': statusClockedIn ? 'session-1' : null,
        'active_seconds_today': 0,
        'quota_target_seconds': 7200,
        'quota_met': false,
      };

  @override
  Future<Map<String, dynamic>> startDialAttempt({required String leadId}) async =>
      {'success': true, 'dial_attempt_id': 'attempt-42'};

  /// Simulates the upload failing (offline) so the dialog goes to the sync queue.
  bool submitFails = false;

  @override
  Future<Map<String, dynamic>> submitCallDialog({
    required String dialAttemptId,
    required String numberE164,
    required DateTime startedAt,
    required int durationSecs,
    String? simSlot,
    required bool callerClaimedConnected,
    required String outcome,
    required List<String> reasonIds,
    String? otherReasonText,
    String? note,
    int? secondsAfterCallEnd,
    DateTime? followUpDueAt,
    String? followUpType,
    String evidenceSource = 'device_log',
  }) async {
    if (submitFails) throw Exception('SocketException: offline');
    return {'success': true};
  }
}

/// A live-location source the test can drive, so the sharer never touches a
/// real GPS radio or foreground service.
class _FakeLiveSource implements PositionSource {
  final StreamController<LocationFix> controller =
      StreamController<LocationFix>.broadcast();

  @override
  Stream<LocationFix> positions() => controller.stream;
}

class _Leads extends LeadRepository {
  _Leads() : super(SupabaseClient('https://mock.supabase.co', 'anon-key'));
}

class _Reasons extends ReasonRepository {
  _Reasons() : super(SupabaseClient('https://mock.supabase.co', 'anon-key'));
  @override
  Future<List<ReasonModel>> fetchActiveReasons() async => [];
}

class _Launcher extends CallLauncherService {
  @override
  Future<bool> launchDialer(String numberE164) async => true;
}

LeadModel _lead() => LeadModel(
      id: 'lead-1',
      name: 'Test Lead',
      phoneE164: '+919876543210',
      status: 'assigned',
      createdAt: DateTime.now(),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('On-duty location check-ins (view model)', () {
    late RecordingCallingRepository repo;
    late CallingViewModel vm;

    setUp(() async {
      SharedPreferences.setMockInitialValues({'device_local_id': 'test-device-uuid'});
      final prefs = await SharedPreferences.getInstance();
      repo = RecordingCallingRepository(StorageService(prefs));
      vm = CallingViewModel(repo, _Leads(), _Reasons(), _Launcher(), CallLogService());
    });

    test('clock-in records exactly one clock_in check-in', () async {
      expect(await vm.clockIn(), true);
      await Future<void>.delayed(Duration.zero);
      expect(repo.checkIns.map((c) => c.kind), ['clock_in']);
      expect(repo.checkIns.single.attemptId, isNull);
      expect(vm.locationIssueMessage, isNull);
    });

    test('no location is captured while off duty', () async {
      expect(await vm.initiateCall(_lead()), false); // blocked: not clocked in
      await Future<void>.delayed(Duration.zero);
      expect(repo.checkIns, isEmpty);
    });

    test('a failed fix never blocks clock-in and is surfaced to the caller', () async {
      repo.nextFailure = LocationFailure.permissionDenied;
      expect(await vm.clockIn(), true); // shift still starts
      await Future<void>.delayed(Duration.zero);
      expect(vm.isClockedIn, true);
      expect(vm.locationIssueMessage, contains('permission'));

      // A later successful check-in clears the warning
      repo.nextFailure = null;
      await vm.clockIn();
      await Future<void>.delayed(Duration.zero);
      expect(vm.locationIssueMessage, isNull);
    });

    test('submitting a call proof records a call_proof check-in for that attempt', () async {
      await vm.clockIn();
      await vm.initiateCall(_lead());
      repo.checkIns.clear();

      vm.setDurationSecs(0);
      vm.setOutcome(PostCallOutcome.notPlaced);
      expect(await vm.submitDialog(), true);
      await Future<void>.delayed(Duration.zero);

      expect(repo.checkIns.length, 1);
      expect(repo.checkIns.single.kind, 'call_proof');
      expect(repo.checkIns.single.attemptId, 'attempt-42');
    });

    test('call proof still records location when the upload is queued offline', () async {
      await vm.clockIn();
      await vm.initiateCall(_lead());
      repo.checkIns.clear();
      repo.submitFails = true;

      vm.setDurationSecs(0);
      vm.setOutcome(PostCallOutcome.notPlaced);
      expect(await vm.submitDialog(), true); // queued, lock released
      await Future<void>.delayed(Duration.zero);

      expect(repo.checkIns.map((c) => c.kind), ['call_proof']);
    });
  });

  group('Location check-in offline queue', () {
    test('stale and corrupt entries are dropped without hitting the network', () async {
      final stale = DateTime.now().toUtc().subtract(const Duration(hours: 50));
      SharedPreferences.setMockInitialValues({
        'pending_location_checkin_queue': [
          jsonEncode({
            'params': {'p_kind': 'clock_in', 'p_latitude': 1.0, 'p_longitude': 2.0},
            'queued_at': stale.toIso8601String(),
          }),
          'not-json',
        ],
      });
      final prefs = await SharedPreferences.getInstance();

      await BackgroundSyncService.processLocationQueue(
        supabase: SupabaseClient('https://mock.supabase.co', 'anon-key'),
        prefs: prefs,
      );

      expect(prefs.getStringList('pending_location_checkin_queue'), isEmpty);
    });

    test('enqueuePendingLocation stores params with the original capture time', () async {
      SharedPreferences.setMockInitialValues({});
      await BackgroundSyncService.enqueuePendingLocation({
        'p_kind': 'call_proof',
        'p_latitude': 12.97,
        'p_longitude': 77.59,
        'p_dial_attempt_id': 'attempt-1',
        'p_captured_at': '2026-12-12T08:00:00.000Z',
      });

      final prefs = await SharedPreferences.getInstance();
      final queue = prefs.getStringList('pending_location_checkin_queue')!;
      expect(queue.length, 1);
      final entry = jsonDecode(queue.single) as Map<String, dynamic>;
      expect(entry['params']['p_dial_attempt_id'], 'attempt-1');
      expect(entry['params']['p_captured_at'], '2026-12-12T08:00:00.000Z');
      expect(entry['queued_at'], isNotNull);
    });

    test('processSyncQueue returns early without touching Supabase when both queues are empty', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final result = await BackgroundSyncService.processSyncQueue(testPrefs: prefs);
      expect(result, {'succeeded': 0, 'pending': 0, 'failed': 0});
    });
  });

  group('On-duty live-location sharing (view model lifecycle)', () {
    late RecordingCallingRepository repo;
    late _FakeLiveSource source;
    late LiveLocationSharer sharer;
    late CallingViewModel vm;

    setUp(() async {
      SharedPreferences.setMockInitialValues({'device_local_id': 'test-device-uuid'});
      final prefs = await SharedPreferences.getInstance();
      repo = RecordingCallingRepository(StorageService(prefs));
      source = _FakeLiveSource();
      sharer = LiveLocationSharer(
        source: source,
        minUploadInterval: Duration.zero,
        uploader: (_) async => true,
      );
      vm = CallingViewModel(
        repo,
        _Leads(),
        _Reasons(),
        _Launcher(),
        CallLogService(),
        liveLocation: sharer,
      );
    });

    test('clock-in starts sharing and clock-out stops it', () async {
      expect(sharer.isRunning, false);

      expect(await vm.clockIn(), true);
      await Future<void>.delayed(Duration.zero);
      expect(sharer.isRunning, true); // streaming for the shift

      repo.statusClockedIn = false; // server agrees the shift ended
      expect(await vm.clockOut(), true);
      await Future<void>.delayed(Duration.zero);
      expect(sharer.isRunning, false); // no off-duty tracking
    });

    test('a fresh work-status refresh starts sharing when already clocked in',
        () async {
      repo.statusClockedIn = true;
      await vm.fetchWorkStatus(); // e.g. app relaunched mid-shift
      await Future<void>.delayed(Duration.zero);
      expect(sharer.isRunning, true);
    });

    test('work-status refresh does not start sharing while off duty', () async {
      repo.statusClockedIn = false;
      await vm.fetchWorkStatus();
      await Future<void>.delayed(Duration.zero);
      expect(sharer.isRunning, false);
    });
  });
}

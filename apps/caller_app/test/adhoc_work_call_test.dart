import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:caller_app/ui/view_models/calling_view_model.dart';
import 'package:caller_app/data/models/reason_model.dart';
import 'package:caller_app/data/repositories/calling_repository.dart';
import 'package:caller_app/data/repositories/lead_repository.dart';
import 'package:caller_app/data/repositories/reason_repository.dart';
import 'package:caller_app/data/services/call_launcher_service.dart';
import 'package:caller_app/data/services/call_log_service.dart';
import 'package:caller_app/data/services/storage_service.dart';
import 'package:caller_app/data/models/lead_model.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _MockCallingRepository extends CallingRepository {
  _MockCallingRepository(StorageService storage)
      : super(SupabaseClient('https://mock.supabase.co', 'anon-key'), storage);

  String? lastAdhocNumber;
  String? lastAdhocName;
  bool clockedIn = false;

  @override
  String get deviceId => 'test-device-uuid';

  @override
  Future<Map<String, dynamic>> startAdhocDialAttempt({
    required String numberE164,
    String? name,
  }) async {
    lastAdhocNumber = numberE164;
    lastAdhocName = name;
    return {
      'success': true,
      'dial_attempt_id': 'adhoc-attempt-1',
      'lead_id': 'adhoc-lead-1',
      'phone_e164': numberE164,
    };
  }

  @override
  Future<Map<String, dynamic>> clockIn() async {
    clockedIn = true;
    return {'success': true, 'session_id': 'sess-1'};
  }

  @override
  Future<Map<String, dynamic>> getCallerWorkStatus() async => {
        'is_clocked_in': clockedIn,
        'current_session_id': clockedIn ? 'sess-1' : null,
        'active_seconds_today': 0,
        'quota_target_seconds': 7200,
        'quota_met': false,
      };
}

class _MockLeadRepository extends LeadRepository {
  _MockLeadRepository()
      : super(SupabaseClient('https://mock.supabase.co', 'anon-key'));
  @override
  Future<LeadModel?> getLeadById(String id) async => null;
}

class _MockReasonRepository extends ReasonRepository {
  _MockReasonRepository()
      : super(SupabaseClient('https://mock.supabase.co', 'anon-key'));
  @override
  Future<List<ReasonModel>> fetchActiveReasons() async => [];
}

class _MockCallLauncher extends CallLauncherService {
  String? launchedNumber;
  @override
  Future<bool> launchDialer(String numberE164) async {
    launchedNumber = numberE164;
    return true;
  }
}

class _MockCallLogService extends CallLogService {}

CallingViewModel _buildVm(_MockCallingRepository repo, _MockCallLauncher launcher) {
  return CallingViewModel(
    repo,
    _MockLeadRepository(),
    _MockReasonRepository(),
    launcher,
    _MockCallLogService(),
  );
}

Future<StorageService> _storage() async {
  SharedPreferences.setMockInitialValues({'device_local_id': 'test-device-uuid'});
  return StorageService(await SharedPreferences.getInstance());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('normalizeToE164', () {
    test('bare 10-digit Indian mobile gets +91', () {
      expect(CallingViewModel.normalizeToE164('9876543210'), '+919876543210');
    });
    test('spaces and dashes are stripped', () {
      expect(CallingViewModel.normalizeToE164('+91 98765-43210'),
          '+919876543210');
    });
    test('leading trunk 0 is dropped', () {
      expect(CallingViewModel.normalizeToE164('09876543210'), '+919876543210');
    });
    test('12-digit starting 91 becomes +91...', () {
      expect(CallingViewModel.normalizeToE164('919876543210'),
          '+919876543210');
    });
    test('empty / junk returns null', () {
      expect(CallingViewModel.normalizeToE164(''), isNull);
      expect(CallingViewModel.normalizeToE164('abc'), isNull);
      expect(CallingViewModel.normalizeToE164('123'), isNull);
    });
  });

  group('initiateAdhocCall', () {
    test('off duty is rejected and nothing is dialed', () async {
      final repo = _MockCallingRepository(await _storage());
      final launcher = _MockCallLauncher();
      final vm = _buildVm(repo, launcher);
      vm.setClockedInForTesting(false);

      final ok = await vm.initiateAdhocCall(numberE164: '+919876543210');

      expect(ok, isFalse);
      expect(vm.isCallLocked, isFalse);
      expect(launcher.launchedNumber, isNull);
      expect(repo.lastAdhocNumber, isNull);
      expect(vm.errorMessage, contains('off duty'));
    });

    test('on duty logs the call, locks, and launches the dialer', () async {
      final repo = _MockCallingRepository(await _storage());
      final launcher = _MockCallLauncher();
      final vm = _buildVm(repo, launcher);
      vm.setClockedInForTesting(true, sessionId: 'sess-1');

      final ok = await vm.initiateAdhocCall(
        numberE164: '+919876543210',
        name: 'Referral Rao',
      );

      expect(ok, isTrue);
      expect(repo.lastAdhocNumber, '+919876543210');
      expect(repo.lastAdhocName, 'Referral Rao');
      expect(vm.isCallLocked, isTrue);
      expect(vm.activeLead?.phoneE164, '+919876543210');
      expect(vm.activeLead?.name, 'Referral Rao');
      expect(vm.activeAttempt?.id, 'adhoc-attempt-1');
      expect(launcher.launchedNumber, '+919876543210');
    });
  });
}

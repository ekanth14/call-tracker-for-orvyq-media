import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/dial_attempt_model.dart';
import '../models/stats_model.dart';
import '../services/background_sync_service.dart';
import '../services/location_service.dart';
import '../services/storage_service.dart';

class CallingRepository {
  final SupabaseClient _supabase;
  final StorageService _storageService;

  final LocationService _locationService;

  CallingRepository(
    this._supabase,
    this._storageService, {
    LocationService? locationService,
  }) : _locationService = locationService ?? LocationService();

  /// Captures one GPS fix and uploads it as an on-duty check-in.
  ///
  /// [kind] is 'clock_in' or 'call_proof' (which requires [dialAttemptId]).
  /// Best-effort: never throws and never blocks the calling workflow. If the
  /// upload fails (e.g. offline) the fix is queued and replayed by background
  /// sync. Returns the failure reason when no fix could be captured, so the UI
  /// can tell the caller why their location was not recorded.
  Future<LocationFailure?> recordLocationCheckIn({
    required String kind,
    String? dialAttemptId,
  }) async {
    try {
      final result = await _locationService.getCurrentFix();
      final fix = result.fix;
      if (fix == null) return result.failure;

      final params = <String, dynamic>{
        'p_kind': kind,
        'p_latitude': fix.latitude,
        'p_longitude': fix.longitude,
        'p_accuracy_m': fix.accuracyM,
        'p_dial_attempt_id': dialAttemptId,
        'p_captured_at': fix.capturedAt.toIso8601String(),
        'p_is_mocked': fix.isMocked,
      };

      try {
        await _supabase.rpc('record_caller_location', params: params);
      } catch (_) {
        await BackgroundSyncService.enqueuePendingLocation(params);
      }
      return null;
    } catch (_) {
      return LocationFailure.unavailable;
    }
  }

  /// Uploads a single on-duty live-location ping (kind 'live').
  ///
  /// Best-effort: returns false and never throws on failure, and never queues
  /// for later replay — a stale live point delivered minutes after the fact
  /// would misrepresent where the caller is now. The server also throttles
  /// live rows, so a slightly chatty client is harmless.
  Future<bool> recordLiveLocation(LocationFix fix) async {
    try {
      await _supabase.rpc('record_caller_location', params: <String, dynamic>{
        'p_kind': 'live',
        'p_latitude': fix.latitude,
        'p_longitude': fix.longitude,
        'p_accuracy_m': fix.accuracyM,
        'p_dial_attempt_id': null,
        'p_captured_at': fix.capturedAt.toIso8601String(),
        'p_is_mocked': fix.isMocked,
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Checks if the current caller has an open dial attempt with no submitted dialog.
  /// Enforces client-side Call Lock (§5 & §8).
  Future<DialAttemptModel?> checkActiveCallLock() async {
    final callerId = _supabase.auth.currentUser?.id;
    if (callerId == null) return null;

    final response = await _supabase
        .from('dial_attempts')
        .select('*')
        .eq('caller_id', callerId)
        .eq('status', 'open')
        .order('dialed_at', ascending: false)
        .limit(1)
        .maybeSingle();

    if (response == null) return null;
    return DialAttemptModel.fromJson(response);
  }

  /// Initiates a dial attempt on the server, enforcing server-side call lock and lead ownership.
  Future<Map<String, dynamic>> startDialAttempt({
    required String leadId,
  }) async {
    final deviceId = _storageService.getOrCreateDeviceId();

    try {
      final res = await _supabase.rpc(
        'start_dial_attempt',
        params: {
          'p_lead_id': leadId,
          'p_device_id': deviceId,
        },
      );

      return Map<String, dynamic>.from(res as Map);
    } catch (e) {
      final message = e.toString();
      if (message.contains('CALL_LOCKED')) {
        throw Exception(
          'Call Locked: You have a pending call attempt that requires post-call notes before making another call.',
        );
      }
      rethrow;
    }
  }

  /// Initiates an ad-hoc work call to a number that is not in the caller's
  /// assigned lead list (a callback, referral, or number given verbally).
  ///
  /// The server enforces that the caller is clocked in (on duty) and the Call
  /// Lock, creates an ad-hoc lead assigned to the caller, and returns a dial
  /// attempt so the rest of the normal call flow (verify + record) applies
  /// unchanged. Off-duty callers and invalid numbers are rejected server-side.
  Future<Map<String, dynamic>> startAdhocDialAttempt({
    required String numberE164,
    String? name,
  }) async {
    final deviceId = _storageService.getOrCreateDeviceId();

    try {
      final res = await _supabase.rpc(
        'start_adhoc_dial_attempt',
        params: {
          'p_number_e164': numberE164,
          'p_device_id': deviceId,
          'p_name': name,
        },
      );
      return Map<String, dynamic>.from(res as Map);
    } catch (e) {
      final message = e.toString();
      if (message.contains('CALL_LOCKED')) {
        throw Exception(
          'Call Locked: Complete post-call notes for your previous call before placing another.',
        );
      }
      if (message.contains('NOT_ON_DUTY')) {
        throw Exception('Clock in before logging a work call.');
      }
      if (message.contains('INVALID_NUMBER')) {
        throw Exception('Enter a valid phone number.');
      }
      rethrow;
    }
  }

  /// Authoritative device ID generated or retrieved locally
  String get deviceId => _storageService.getOrCreateDeviceId();

  /// Submits the mandatory post-call dialog and matched call-log facts to the server.
  /// Releases Call Lock and persists immutable disposition.
  Future<Map<String, dynamic>> submitCallDialog({
    required String dialAttemptId,
    required String numberE164,
    required DateTime startedAt,
    required int durationSecs,
    String? simSlot,
    required bool callerClaimedConnected,
    required String outcome, // 'interested', 'not_interested', 'callback', etc.
    required List<String> reasonIds,
    String? otherReasonText,
    String? note,
    int? secondsAfterCallEnd,
    DateTime? followUpDueAt,
    String? followUpType, // 'call', 'whatsapp', 'email', 'meeting'
    String evidenceSource = 'device_log', // 'device_log' or 'manual'
  }) async {
    final devId = deviceId;
    final clientTime = DateTime.now().toUtc();
    final clockSkewSecs = (DateTime.now().toUtc().millisecondsSinceEpoch -
            clientTime.millisecondsSinceEpoch) ~/
        1000;

    final baseParams = <String, dynamic>{
      'p_dial_attempt_id': dialAttemptId,
      'p_device_id': devId,
      'p_number_e164': numberE164,
      'p_call_type': 'outgoing',
      'p_started_at': startedAt.toUtc().toIso8601String(),
      'p_duration_secs': durationSecs,
      'p_sim_slot': simSlot,
      'p_clock_skew_secs': clockSkewSecs,
      'p_caller_claimed_connected': callerClaimedConnected,
      'p_outcome': outcome,
      'p_reason_ids': reasonIds,
      'p_other_reason_text': otherReasonText,
      'p_note': note,
      'p_seconds_after_call_end': secondsAfterCallEnd ?? 0,
      'p_follow_up_due_at': followUpDueAt?.toUtc().toIso8601String(),
      'p_follow_up_type': followUpType,
    };

    try {
      final res = await _supabase.rpc(
        'submit_call_dialog',
        params: {
          ...baseParams,
          'p_evidence_source': evidenceSource,
        },
      );
      return Map<String, dynamic>.from(res as Map);
    } catch (e) {
      final errStr = e.toString();
      if (errStr.contains('p_evidence_source') ||
          errStr.contains('PGRST202') ||
          errStr.contains('schema cache')) {
        final res = await _supabase.rpc(
          'submit_call_dialog',
          params: baseParams,
        );
        return Map<String, dynamic>.from(res as Map);
      }
      rethrow;
    }
  }

  /// Retrieves today's calling metrics for the authenticated caller
  Future<StatsModel> getTodayStats() async {
    final callerId = _supabase.auth.currentUser?.id;
    if (callerId == null) return StatsModel();

    final now = DateTime.now();
    final startOfDay = DateTime(now.year, now.month, now.day).toUtc();

    try {
      final callsRes = await _supabase
          .from('calls')
          .select('id, talk_secs, dispositions(outcome)')
          .eq('caller_id', callerId)
          .gte('initiated_at', startOfDay.toIso8601String());

      final List<dynamic> calls = callsRes as List<dynamic>;
      final totalCalls = calls.length;
      int connectedCalls = 0;
      int interestedCount = 0;

      for (final call in calls) {
        final talkSecs = (call['talk_secs'] as num?)?.toInt() ?? 0;
        if (talkSecs >= 10) {
          connectedCalls++;
        }
        final disp = call['dispositions'];
        if (disp != null) {
          if (disp is List && disp.isNotEmpty) {
            if (disp[0]['outcome'] == 'interested') interestedCount++;
          } else if (disp is Map && disp['outcome'] == 'interested') {
            interestedCount++;
          }
        }
      }

      final followUpsRes = await _supabase
          .from('follow_ups')
          .select('id')
          .eq('assigned_to', callerId)
          .eq('status', 'open')
          .lte(
            'due_at',
            DateTime(now.year, now.month, now.day, 23, 59, 59)
                .toUtc()
                .toIso8601String(),
          );

      final followUpsCount = (followUpsRes as List<dynamic>).length;

      return StatsModel(
        totalCallsToday: totalCalls,
        connectedCallsToday: connectedCalls,
        interestedToday: interestedCount,
        pendingCallbacksToday: followUpsCount,
      );
    } catch (_) {
      return StatsModel();
    }
  }

  /// Clocks in the authenticated caller, establishing an active work session.
  Future<Map<String, dynamic>> clockIn() async {
    final res = await _supabase.rpc('clock_in');
    return Map<String, dynamic>.from(res as Map);
  }

  /// Clocks out the caller, closing their active work session.
  Future<Map<String, dynamic>> clockOut({String? sessionId}) async {
    final callerId = _supabase.auth.currentUser?.id;
    var targetSessionId = sessionId;

    // If no session ID passed, resolve the active session directly
    if (targetSessionId == null && callerId != null) {
      try {
        final activeRow = await _supabase
            .from('caller_work_sessions')
            .select('id')
            .eq('caller_id', callerId)
            .eq('is_active', true)
            .order('started_at', ascending: false)
            .limit(1)
            .maybeSingle();
        if (activeRow != null) {
          targetSessionId = activeRow['id'] as String?;
        }
      } catch (_) {}
    }

    final res = await _supabase.rpc(
      'clock_out',
      params: targetSessionId != null ? {'p_session_id': targetSessionId} : {},
    );
    return Map<String, dynamic>.from(res as Map);
  }

  /// Retrieves the authoritative live work session status for the caller.
  Future<Map<String, dynamic>> getCallerWorkStatus() async {
    final userId = _supabase.auth.currentUser?.id;

    // 1. Try authoritative get_caller_work_status RPC
    try {
      final res = await _supabase.rpc('get_caller_work_status');
      if (res != null) {
        final map = Map<String, dynamic>.from(res as Map);
        if (map.containsKey('is_clocked_in')) {
          return map;
        }
      }
    } catch (_) {}

    // 2. Try get_daily_caller_quota RPC
    if (userId != null) {
      try {
        final quotaRes = await _supabase.rpc('get_daily_caller_quota', params: {
          'p_caller_id': userId,
        });
        if (quotaRes != null) {
          final q = Map<String, dynamic>.from(quotaRes as Map);
          if (q.containsKey('is_clocked_in')) {
            return {
              'is_clocked_in': q['is_clocked_in'] == true,
              'current_session_id': q['current_session_id'],
              'active_seconds_today': (q['active_seconds'] as num?)?.toInt() ?? 0,
              'quota_target_seconds': (q['quota_target_seconds'] as num?)?.toInt() ?? 7200,
              'quota_met': q['quota_met'] == true,
            };
          }
        }
      } catch (_) {}
    }

    // 3. Resilient Direct Table Fallback: query caller_work_sessions table directly!
    // Ensures status is accurate even before remote RPC migrations are applied.
    if (userId != null) {
      try {
        final now = DateTime.now().toUtc();
        final startOfDay = DateTime.utc(now.year, now.month, now.day);

        final activeSession = await _supabase
            .from('caller_work_sessions')
            .select('*')
            .eq('caller_id', userId)
            .eq('is_active', true)
            .order('started_at', ascending: false)
            .limit(1)
            .maybeSingle();

        final todaySessions = await _supabase
            .from('caller_work_sessions')
            .select('started_at, ended_at, duration_seconds, is_active')
            .eq('caller_id', userId)
            .gte('started_at', startOfDay.toIso8601String());

        int totalTodaySeconds = 0;
        if (todaySessions is List) {
          for (final s in todaySessions) {
            final isAct = s['is_active'] == true;
            if (isAct) {
              final startedAt = DateTime.tryParse(s['started_at']?.toString() ?? '') ?? now;
              totalTodaySeconds += now.difference(startedAt).inSeconds.clamp(0, 86400);
            } else {
              totalTodaySeconds += (s['duration_seconds'] as num?)?.toInt() ?? 0;
            }
          }
        }

        return {
          'is_clocked_in': activeSession != null,
          'current_session_id': activeSession?['id'] as String?,
          'active_seconds_today': totalTodaySeconds,
          'quota_target_seconds': 7200,
          'quota_met': totalTodaySeconds >= 7200,
        };
      } catch (_) {}
    }

    return {
      'is_clocked_in': false,
      'current_session_id': null,
      'active_seconds_today': 0,
      'quota_target_seconds': 7200,
      'quota_met': false,
    };
  }
}


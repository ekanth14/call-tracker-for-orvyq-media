import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:caller_app/data/models/device_call_log_model.dart';
import 'package:caller_app/data/models/lead_model.dart';
import 'package:caller_app/data/models/reason_model.dart';
import 'package:caller_app/data/repositories/calling_repository.dart';
import 'package:caller_app/data/repositories/lead_repository.dart';
import 'package:caller_app/data/repositories/reason_repository.dart';
import 'package:caller_app/data/services/call_launcher_service.dart';
import 'package:caller_app/data/services/call_log_service.dart';
import 'package:caller_app/data/services/call_recording_matcher.dart';
import 'package:caller_app/data/services/call_recording_service.dart';
import 'package:caller_app/data/services/location_service.dart';
import 'package:caller_app/data/services/storage_service.dart';
import 'package:caller_app/ui/view_models/calling_view_model.dart';

// ---------------------------------------------------------------------------
// Fixtures
// ---------------------------------------------------------------------------

const lead = '+919876543210';
final callStart = DateTime.utc(2026, 12, 12, 5, 0, 0); // 10:30 IST
const talk = 170;

DeviceRecordingFile file(
  String name, {
  String folder = 'Recordings/Call/',
  int durationSecs = 175,
  Duration savedAfterStart = const Duration(seconds: 185),
  int size = 250000,
  String mime = 'audio/mp4',
  String? uri,
}) {
  final saved = callStart.add(savedAfterStart);
  return DeviceRecordingFile(
    uri: uri ?? 'content://media/external/audio/media/${name.hashCode.abs()}',
    displayName: name,
    relativePath: folder,
    sizeBytes: size,
    durationMs: durationSecs * 1000,
    mimeType: mime,
    dateAdded: saved,
    dateModified: saved,
  );
}

RecordingMatch? pick(List<DeviceRecordingFile> files,
        {int talkSecs = talk, Set<String> exclude = const {}}) =>
    CallRecordingMatcher.pick(
      files: files,
      leadPhoneE164: lead,
      callStartedAt: callStart,
      talkSecs: talkSecs,
      excludeUris: exclude,
    );

/// Native bridge stand-in.
class FakeFinder extends CallRecordingFinder {
  bool permission = true;
  bool grantOnRequest = true;
  int permissionRequests = 0;
  List<DeviceRecordingFile> files = [];
  Object? listError;
  final List<String> copied = [];
  final List<String> deleted = [];
  int listCalls = 0;

  @override
  Future<int> sdkInt() async => 34;

  @override
  Future<bool> hasPermission() async => permission;

  @override
  Future<bool> requestPermission() async {
    permissionRequests++;
    if (grantOnRequest) permission = true;
    return permission;
  }

  @override
  Future<List<DeviceRecordingFile>> listAudio(DateTime from, DateTime to) async {
    listCalls++;
    if (listError != null) throw listError!;
    return files
        .where((f) =>
            !(f.dateAdded.isBefore(from) && f.dateModified.isBefore(from)) &&
            !(f.dateAdded.isAfter(to) && f.dateModified.isAfter(to)))
        .toList();
  }

  @override
  Future<String> copyToCache(String uri, String fileName) async {
    copied.add(fileName);
    return '/cache/call_recordings/$fileName';
  }

  @override
  Future<void> deleteCached(String path) async => deleted.add(path);
}

class FakeBackend implements RecordingBackend {
  @override
  String? userId = 'caller-uuid';
  bool enabled = true;
  Object? enabledError;
  Object? uploadError;
  Object? attachError;
  final List<({String path, String local, String type})> uploads = [];
  final List<Map<String, dynamic>> attaches = [];

  @override
  Future<bool> isRecordingEnabled() async {
    if (enabledError != null) throw enabledError!;
    return enabled;
  }

  @override
  Future<void> upload(String storagePath, String localPath, String contentType) async {
    if (uploadError != null) throw uploadError!;
    uploads.add((path: storagePath, local: localPath, type: contentType));
  }

  @override
  Future<Map<String, dynamic>> attach(Map<String, dynamic> params) async {
    if (attachError != null) throw attachError!;
    attaches.add(params);
    return {'success': true, 'duplicate': false};
  }
}

RecordingJob job({String id = 'attempt-1', DateTime? queuedAt, int talkSecs = talk}) =>
    RecordingJob(
      dialAttemptId: id,
      leadPhoneE164: lead,
      callStartedAt: callStart,
      talkSecs: talkSecs,
      queuedAt: queuedAt ?? callStart.add(const Duration(minutes: 4)),
    );

final soon = callStart.add(const Duration(minutes: 5));
final muchLater = callStart.add(const Duration(hours: 2));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // -------------------------------------------------------------------------
  group('Matching a dialer recording to the lead call', () {
    test('Samsung: lead number with spaces in the file name', () {
      final m = pick([file('Call recording +91 98765 43210_261212_103045.m4a')]);
      expect(m, isNotNull);
      expect(m!.matchMethod, 'number_in_name');
      expect(m.extension, 'm4a');
      expect(m.mimeType, 'audio/mp4');
    });

    test('Xiaomi: number twice plus a long timestamp', () {
      final m = pick([
        file('98765 43210(9876543210)_20261212103045.mp3',
            folder: 'MIUI/sound_recorder/call_rec/', mime: 'audio/mpeg'),
      ]);
      expect(m?.matchMethod, 'number_in_name');
      expect(m?.mimeType, 'audio/mpeg');
    });

    test('Oppo/Realme folder, saved contact name: matched on time and length', () {
      final m = pick([
        file('Arjun Patel 2026-12-12 10-30-45.m4a',
            folder: 'Music/Recordings/Call Recordings/'),
      ]);
      expect(m?.matchMethod, 'time_and_duration');
    });

    test('timestamps and epoch numbers are not mistaken for other phone numbers', () {
      expect(
          pick([file('Arjun_20261212103045.amr', folder: 'Record/Call/', mime: 'audio/amr')])
              ?.matchMethod,
          'time_and_duration');
      expect(pick([file('call_1765535445000.amr', folder: 'Recordings/', mime: 'audio/amr')]),
          isNotNull);
    });

    test('a recording whose name has a different number is never used', () {
      expect(pick([file('Call recording 91234 56780_261212_103045.m4a')]), isNull);
      expect(pick([file('Call recording +919123456780_261212_103045.m4a')]), isNull);
    });

    test('WhatsApp voice notes and voice memos are never used', () {
      expect(
        pick([
          file('PTT-20261212-WA0003.opus',
              folder: 'Android/media/com.whatsapp/WhatsApp/Media/WhatsApp Voice Notes/202650/',
              mime: 'audio/ogg'),
        ]),
        isNull,
      );
      expect(pick([file('Voice 001.m4a', folder: 'Recordings/Voice Recorder/')]), isNull);
    });

    test('files outside the time window are ignored', () {
      expect(
          pick([
            file('Call recording 9876543210_261212_123000.m4a',
                savedAfterStart: const Duration(hours: 2)),
          ]),
          isNull);
      expect(
          pick([
            file('Call recording 9876543210_261212_100000.m4a',
                savedAfterStart: const Duration(minutes: -30)),
          ]),
          isNull);
    });

    test('without the number, the length must fit the talk time', () {
      expect(pick([file('Call recording Arjun.m4a', durationSecs: 40)]), isNull);
      expect(pick([file('Call recording Arjun.m4a', durationSecs: 300)]), isNull);
      expect(pick([file('Call recording Arjun.m4a', durationSecs: 168)]), isNotNull);
      expect(pick([file('Call recording Arjun.m4a', durationSecs: 0)]), isNull);
    });

    test('unconnected calls (0s talk) never pick a file', () {
      expect(pick([file('Call recording 9876543210.m4a')], talkSecs: 0), isNull);
    });

    test('a number match beats a length-only match; used files are skipped', () {
      final byName = file('Call recording 9876543210_261212_103045.m4a', uri: 'u-name');
      final byLength = file('Call recording Unknown.m4a', uri: 'u-length');
      expect(pick([byLength, byName])!.file.uri, 'u-name');
      expect(pick([byLength, byName], exclude: {'u-name'})!.file.uri, 'u-length');
    });

    test('unsupported or empty files are skipped', () {
      expect(pick([file('Call recording 9876543210.txt', mime: 'text/plain')]), isNull);
      expect(pick([file('Call recording 9876543210.m4a', size: 0)]), isNull);
    });
  });

  // -------------------------------------------------------------------------
  group('Uploading one recording', () {
    late FakeFinder finder;
    late FakeBackend backend;
    late CallRecordingUploader uploader;

    setUp(() {
      finder = FakeFinder()
        ..files = [file('Call recording +91 98765 43210_261212_103045.m4a')];
      backend = FakeBackend();
      uploader = CallRecordingUploader(backend: backend, finder: finder);
    });

    test('uploads into the caller folder, attaches, and deletes the cache copy', () async {
      String? usedUri;
      final outcome = await uploader.process(job(), now: soon, onUploaded: (u) => usedUri = u);
      expect(outcome, RecordingOutcome.uploaded);
      expect(backend.uploads.single.path, 'caller-uuid/attempt-1.m4a');
      expect(backend.uploads.single.type, 'audio/mp4');
      final params = backend.attaches.single;
      expect(params['p_dial_attempt_id'], 'attempt-1');
      expect(params['p_storage_path'], 'caller-uuid/attempt-1.m4a');
      expect(params['p_match_method'], 'number_in_name');
      expect(params['p_duration_seconds'], 175);
      expect(params['p_source_path'], startsWith('Recordings/Call/'));
      expect(finder.deleted, ['/cache/call_recordings/attempt-1.m4a']);
      expect(usedUri, finder.files.single.uri);
    });

    test('does nothing when the owner has recording switched off', () async {
      backend.enabled = false;
      expect(await uploader.process(job(), now: soon), RecordingOutcome.disabled);
      expect(finder.listCalls, 0);
      expect(backend.uploads, isEmpty);
    });

    test('server without the recording migration counts as switched off', () async {
      backend.enabledError = Exception('PGRST202: Could not find the function');
      expect(await uploader.process(job(), now: soon), RecordingOutcome.disabled);
    });

    test('offline while checking the switch: try later', () async {
      backend.enabledError = const SocketException('offline');
      expect(await uploader.process(job(), now: soon), RecordingOutcome.retryLater);
    });

    test('missing audio permission is reported, nothing is read', () async {
      finder.permission = false;
      expect(await uploader.process(job(), now: soon), RecordingOutcome.noPermission);
      expect(finder.listCalls, 0);
    });

    test('no recording yet keeps waiting, then gives up after the grace period', () async {
      finder.files = [];
      expect(await uploader.process(job(), now: soon), RecordingOutcome.notFoundYet);
      expect(await uploader.process(job(), now: muchLater), RecordingOutcome.notFound);
    });

    test('call proof not synced yet: wait, and still clean up the cache copy', () async {
      backend.attachError = Exception('CALL_NOT_SUBMITTED: Submit the post-call dialog first.');
      expect(await uploader.process(job(), now: soon), RecordingOutcome.waitingForCall);
      expect(finder.deleted, hasLength(1));
    });

    test('upload network failure: try later', () async {
      backend.uploadError = const SocketException('Connection reset');
      expect(await uploader.process(job(), now: soon), RecordingOutcome.retryLater);
    });

    test('native bridge missing (background isolate): try later', () async {
      finder.listError = MissingPluginException('no channel');
      expect(await uploader.process(job(), now: soon), RecordingOutcome.retryLater);
    });

    test('logged out: try later', () async {
      backend.userId = null;
      expect(await uploader.process(job(), now: soon), RecordingOutcome.retryLater);
    });

    test('server errors are sorted into wait / stop / retry', () {
      expect(CallRecordingUploader.classifyServerError('RECORDING_DISABLED: off'),
          RecordingOutcome.disabled);
      expect(CallRecordingUploader.classifyServerError('Dial attempt not found.'),
          RecordingOutcome.rejected);
      expect(
          CallRecordingUploader.classifyServerError(
              'new row violates row-level security policy for table "objects"'),
          RecordingOutcome.rejected);
      expect(CallRecordingUploader.classifyServerError('ClientException: timeout'),
          RecordingOutcome.retryLater);
    });
  });

  // -------------------------------------------------------------------------
  group('Recording upload queue', () {
    late FakeFinder finder;
    late FakeBackend backend;
    late CallRecordingQueue queue;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      finder = FakeFinder();
      backend = FakeBackend();
      queue = CallRecordingQueue(
        uploader: CallRecordingUploader(backend: backend, finder: finder),
      );
    });

    test('finished jobs leave the queue, waiting ones stay', () async {
      finder.files = [];
      await queue.enqueue(job(queuedAt: DateTime.now().toUtc()));
      await queue.enqueue(job(queuedAt: DateTime.now().toUtc())); // same attempt: no duplicate
      expect(await queue.pendingCount(), 1);

      expect(await queue.process(now: DateTime.now()), RecordingOutcome.notFoundYet);
      expect(await queue.pendingCount(), 1);

      finder.files = [file('Call recording 9876543210_261212_103045.m4a')];
      expect(await queue.process(now: DateTime.now()), RecordingOutcome.uploaded);
      expect(await queue.pendingCount(), 0);
      expect(backend.uploads, hasLength(1));
    });

    test('one phone file is never attached to two calls', () async {
      final shared = file('Call recording 9876543210_261212_103045.m4a', uri: 'u-1');
      finder.files = [shared];
      await queue.enqueue(job(id: 'attempt-1', queuedAt: DateTime.now().toUtc()));
      await queue.process(now: DateTime.now());
      await queue.enqueue(job(id: 'attempt-2', queuedAt: DateTime.now().toUtc()));
      expect(await queue.process(now: DateTime.now()), RecordingOutcome.notFoundYet);
      expect(backend.uploads.map((u) => u.path), ['caller-uuid/attempt-1.m4a']);
    });

    test('jobs older than 72 hours are dropped without any work', () async {
      await queue.enqueue(job(queuedAt: DateTime.now().toUtc().subtract(const Duration(hours: 80))));
      expect(await queue.process(), isNull);
      expect(await queue.pendingCount(), 0);
      expect(finder.listCalls, 0);
    });

    test('hasPending reflects the stored queue', () async {
      final prefs = await SharedPreferences.getInstance();
      expect(CallRecordingQueue.hasPending(prefs), false);
      await queue.enqueue(job());
      expect(CallRecordingQueue.hasPending(prefs), true);
    });
  });

  // -------------------------------------------------------------------------
  group('Call flow (view model)', () {
    late FakeFinder finder;
    late FakeBackend backend;
    late _Repo repo;
    late _CallLog callLog;
    late CallingViewModel vm;

    setUp(() async {
      SharedPreferences.setMockInitialValues({'device_local_id': 'test-device-uuid'});
      final prefs = await SharedPreferences.getInstance();
      CallingViewModel.recordingSaveDelay = Duration.zero;
      CallingViewModel.recordingRetryDelay = const Duration(hours: 1);
      finder = FakeFinder();
      backend = FakeBackend();
      repo = _Repo(StorageService(prefs));
      callLog = _CallLog();
      vm = CallingViewModel(
        repo,
        _Leads(),
        _Reasons(),
        _Launcher(),
        callLog,
        recordingQueue: CallRecordingQueue(
          uploader: CallRecordingUploader(backend: backend, finder: finder),
        ),
      );
    });

    tearDown(() => vm.dispose());

    Future<void> settle() async {
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    Future<void> makeConnectedCall({required DateTime startedAt, int secs = talk}) async {
      await vm.clockIn();
      await settle();
      await vm.initiateCall(_lead());
      callLog.next = DeviceCallLogModel(
        numberE164: lead,
        rawNumber: '+91 98765 43210',
        callType: 'outgoing',
        startedAt: startedAt,
        durationSecs: secs,
        simSlot: 'SIM 1',
        timestampMillis: startedAt.millisecondsSinceEpoch,
      );
      expect(await vm.detectCallLog(timeout: const Duration(seconds: 1)), true);
      vm.setOutcome(PostCallOutcome.callback);
    }

    test('clock-in asks once for audio access when recording is on', () async {
      finder.permission = false;
      await vm.clockIn();
      await settle();
      expect(finder.permissionRequests, 1);
      expect(vm.callRecordingEnabled, true);
    });

    test('clock-in does not ask for audio access when recording is off', () async {
      finder.permission = false;
      backend.enabled = false;
      await vm.clockIn();
      await settle();
      expect(finder.permissionRequests, 0);
      expect(vm.callRecordingEnabled, false);
    });

    test('a verified connected call uploads its recording after the dialog', () async {
      final started = DateTime.now().toUtc().subtract(const Duration(minutes: 4));
      finder.files = [
        DeviceRecordingFile(
          uri: 'content://media/external/audio/media/77',
          displayName: 'Call recording +91 98765 43210_261212_103045.m4a',
          relativePath: 'Recordings/Call/',
          sizeBytes: 300000,
          durationMs: 172000,
          mimeType: 'audio/mp4',
          dateAdded: started.add(const Duration(seconds: 180)),
          dateModified: started.add(const Duration(seconds: 180)),
        ),
      ];
      await makeConnectedCall(startedAt: started);
      expect(await vm.submitDialog(), true);
      await settle();

      expect(backend.uploads.single.path, 'caller-uuid/attempt-42.m4a');
      expect(backend.attaches.single['p_dial_attempt_id'], 'attempt-42');
      expect(vm.lastRecordingOutcome, RecordingOutcome.uploaded);
      expect(vm.recordingIssueMessage, isNull);
    });

    test('a call that was never connected is not matched to any recording', () async {
      await vm.clockIn();
      await settle();
      await vm.initiateCall(_lead());
      vm.setDurationSecs(0);
      vm.setOutcome(PostCallOutcome.notPlaced);
      expect(await vm.submitDialog(), true);
      await settle();
      expect(finder.listCalls, 0);
      expect(backend.uploads, isEmpty);
    });

    test('a call proof queued offline keeps its recording queued too', () async {
      final started = DateTime.now().toUtc().subtract(const Duration(minutes: 4));
      finder.files = [
        DeviceRecordingFile(
          uri: 'content://media/external/audio/media/78',
          displayName: 'Call recording 9876543210.m4a',
          relativePath: 'Recordings/Call/',
          sizeBytes: 300000,
          durationMs: 172000,
          mimeType: 'audio/mp4',
          dateAdded: started.add(const Duration(seconds: 180)),
          dateModified: started.add(const Duration(seconds: 180)),
        ),
      ];
      backend.attachError = Exception('CALL_NOT_SUBMITTED: Submit the post-call dialog first.');
      repo.submitFails = true;
      await makeConnectedCall(startedAt: started);
      expect(await vm.submitDialog(), true);
      await settle();
      expect(vm.lastRecordingOutcome, RecordingOutcome.waitingForCall);
      final prefs = await SharedPreferences.getInstance();
      expect(CallRecordingQueue.hasPending(prefs), true);
    });

    test('denied audio access shows a message with a way to allow it', () async {
      final started = DateTime.now().toUtc().subtract(const Duration(minutes: 4));
      finder
        ..permission = false
        ..grantOnRequest = false;
      await makeConnectedCall(startedAt: started);
      expect(await vm.submitDialog(), true);
      await settle();
      expect(vm.recordingNeedsPermission, true);
      expect(vm.recordingIssueMessage, contains('audio files'));

      finder.grantOnRequest = true;
      await vm.requestRecordingPermission();
      await settle();
      expect(vm.recordingNeedsPermission, false);
    });
  });
}

// ---------------------------------------------------------------------------
// View-model fakes
// ---------------------------------------------------------------------------

class _Repo extends CallingRepository {
  bool submitFails = false;

  _Repo(StorageService storage)
      : super(SupabaseClient('https://mock.supabase.co', 'anon-key'), storage);

  @override
  String get deviceId => 'test-device-uuid';

  @override
  Future<LocationFailure?> recordLocationCheckIn({
    required String kind,
    String? dialAttemptId,
  }) async =>
      null;

  @override
  Future<Map<String, dynamic>> clockIn() async =>
      {'success': true, 'session_id': 'session-1'};

  @override
  Future<Map<String, dynamic>> getCallerWorkStatus() async => {
        'is_clocked_in': true,
        'current_session_id': 'session-1',
        'active_seconds_today': 0,
        'quota_target_seconds': 7200,
      };

  @override
  Future<Map<String, dynamic>> startDialAttempt({required String leadId}) async =>
      {'success': true, 'dial_attempt_id': 'attempt-42'};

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
    return {'success': true, 'call_id': 'call-1'};
  }
}

class _CallLog extends CallLogService {
  DeviceCallLogModel? next;

  @override
  Future<DeviceCallLogModel?> matchOutgoingCallForLead({
    required String leadPhoneE164,
    required DateTime dialedAfter,
    bool isClockedIn = true,
    Duration timeout = const Duration(seconds: 15),
    Duration interval = const Duration(milliseconds: 1500),
    void Function(int secondsRemaining)? onProgress,
  }) async =>
      isClockedIn ? next : null;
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
      phoneE164: lead,
      status: 'assigned',
      createdAt: DateTime.now(),
    );

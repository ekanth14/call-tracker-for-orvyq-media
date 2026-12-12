import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'call_recording_matcher.dart';

/// Uploads the phone dialer's recording of each lead call for owner review.
///
/// Flow per call (after the post-call dialog is submitted):
///   1. ask the server whether recording is switched on;
///   2. list the audio files saved around the call (native, read-only);
///   3. pick the recording of that call ([CallRecordingMatcher]);
///   4. upload it to the private 'call-recordings' bucket, in the caller's own
///      folder, named after the dial attempt;
///   5. attach it to the call with the attach_call_recording() RPC.
/// Jobs that cannot finish yet (offline, dialog not synced, recorder still
/// saving) stay in a small local queue and are retried while the app is open.

/// Read-only bridge to the dialer recordings (MainActivity -> CallRecordingsChannel).
class CallRecordingFinder {
  static const MethodChannel _channel =
      MethodChannel('com.orvyqmedia.caller_app/call_recordings');

  Future<int> sdkInt() async =>
      (await _channel.invokeMethod<int>('sdkInt')) ?? 0;

  Future<bool> hasPermission() async =>
      (await _channel.invokeMethod<bool>('hasPermission')) ?? false;

  /// Shows the system prompt for audio file access (READ_MEDIA_AUDIO on
  /// Android 13+, storage before). Returns true when granted.
  Future<bool> requestPermission() async {
    final permission =
        await sdkInt() >= 33 ? Permission.audio : Permission.storage;
    final status = await permission.request();
    return status.isGranted || status.isLimited;
  }

  Future<List<DeviceRecordingFile>> listAudio(DateTime from, DateTime to) async {
    final raw = await _channel.invokeListMethod<Map<dynamic, dynamic>>(
      'listAudio',
      {
        'fromMs': from.millisecondsSinceEpoch,
        'toMs': to.millisecondsSinceEpoch,
      },
    );
    return (raw ?? const [])
        .map(DeviceRecordingFile.fromMap)
        .toList(growable: false);
  }

  /// Copies one recording into the app's private cache; returns its path.
  Future<String> copyToCache(String uri, String fileName) async {
    final path = await _channel.invokeMethod<String>(
      'copyToCache',
      {'uri': uri, 'fileName': fileName},
    );
    if (path == null) throw StateError('Recording could not be copied');
    return path;
  }

  Future<void> deleteCached(String path) async {
    try {
      final f = File(path);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}

/// Server calls needed for one upload (an interface so tests can fake it).
abstract class RecordingBackend {
  String? get userId;
  Future<bool> isRecordingEnabled();
  Future<void> upload(String storagePath, String localPath, String contentType);
  Future<Map<String, dynamic>> attach(Map<String, dynamic> params);
}

class SupabaseRecordingBackend implements RecordingBackend {
  static const String bucket = 'call-recordings';
  final SupabaseClient _supabase;

  SupabaseRecordingBackend(this._supabase);

  @override
  String? get userId => _supabase.auth.currentUser?.id;

  @override
  Future<bool> isRecordingEnabled() async {
    final res = await _supabase.rpc('is_call_recording_enabled');
    return res == true;
  }

  @override
  Future<void> upload(
      String storagePath, String localPath, String contentType) async {
    try {
      await _supabase.storage.from(bucket).upload(
            storagePath,
            File(localPath),
            fileOptions: FileOptions(contentType: contentType, upsert: false),
          );
    } on StorageException catch (e) {
      // Already uploaded by an earlier attempt that failed before attaching.
      final msg = e.message.toLowerCase();
      if (e.statusCode == '409' ||
          msg.contains('already exists') ||
          msg.contains('duplicate')) {
        return;
      }
      rethrow;
    }
  }

  @override
  Future<Map<String, dynamic>> attach(Map<String, dynamic> params) async {
    final res = await _supabase.rpc('attach_call_recording', params: params);
    return Map<String, dynamic>.from(res as Map);
  }
}

/// One lead call whose recording should be uploaded.
class RecordingJob {
  final String dialAttemptId;
  final String leadPhoneE164;
  final DateTime callStartedAt;
  final int talkSecs;
  final DateTime queuedAt;
  int attempts;
  String? lastError;

  RecordingJob({
    required this.dialAttemptId,
    required this.leadPhoneE164,
    required this.callStartedAt,
    required this.talkSecs,
    DateTime? queuedAt,
    this.attempts = 0,
    this.lastError,
  }) : queuedAt = (queuedAt ?? DateTime.now()).toUtc();

  Map<String, dynamic> toJson() => {
        'dial_attempt_id': dialAttemptId,
        'lead_phone_e164': leadPhoneE164,
        'call_started_at': callStartedAt.toUtc().toIso8601String(),
        'talk_secs': talkSecs,
        'queued_at': queuedAt.toIso8601String(),
        'attempts': attempts,
        'last_error': lastError,
      };

  factory RecordingJob.fromJson(Map<String, dynamic> json) => RecordingJob(
        dialAttemptId: json['dial_attempt_id'] as String,
        leadPhoneE164: json['lead_phone_e164'] as String,
        callStartedAt: DateTime.parse(json['call_started_at'] as String),
        talkSecs: (json['talk_secs'] as num).toInt(),
        queuedAt: DateTime.parse(json['queued_at'] as String),
        attempts: (json['attempts'] as num?)?.toInt() ?? 0,
        lastError: json['last_error'] as String?,
      );
}

enum RecordingOutcome {
  /// Uploaded and attached to the call.
  uploaded,

  /// The owner switched call recording off (or it is not set up yet).
  disabled,

  /// The phone saved no recording for this call (auto-record is probably off).
  notFound,

  /// Nothing found yet; the dialer may still be saving the file.
  notFoundYet,

  /// The caller has not allowed access to audio files.
  noPermission,

  /// The post-call dialog has not reached the server yet (offline).
  waitingForCall,

  /// Network or temporary problem; try again later.
  retryLater,

  /// The server refused this recording for good.
  rejected;

  /// Whether the job is finished (removed from the queue).
  bool get isFinal => switch (this) {
        uploaded || disabled || notFound || rejected => true,
        _ => false,
      };
}

class CallRecordingUploader {
  /// How long to keep looking for a recording that has not appeared yet.
  static const Duration notFoundGrace = Duration(minutes: 30);

  final RecordingBackend backend;
  final CallRecordingFinder finder;

  CallRecordingUploader({required this.backend, CallRecordingFinder? finder})
      : finder = finder ?? CallRecordingFinder();

  Future<RecordingOutcome> process(
    RecordingJob job, {
    Set<String> usedUris = const {},
    void Function(String uri)? onUploaded,
    DateTime? now,
  }) async {
    final clock = (now ?? DateTime.now()).toUtc();
    final uid = backend.userId;
    if (uid == null) return RecordingOutcome.retryLater;

    try {
      if (!await backend.isRecordingEnabled()) return RecordingOutcome.disabled;
    } catch (e) {
      final err = e.toString().toLowerCase();
      // Server not updated yet: the feature is simply not available.
      if (err.contains('pgrst202') || err.contains('does not exist')) {
        return RecordingOutcome.disabled;
      }
      return RecordingOutcome.retryLater;
    }

    String? cachedPath;
    try {
      if (!await finder.hasPermission()) return RecordingOutcome.noPermission;

      final files = await finder.listAudio(
        CallRecordingMatcher.windowStart(job.callStartedAt),
        CallRecordingMatcher.windowEnd(job.callStartedAt, job.talkSecs),
      );
      final match = CallRecordingMatcher.pick(
        files: files,
        leadPhoneE164: job.leadPhoneE164,
        callStartedAt: job.callStartedAt,
        talkSecs: job.talkSecs,
        excludeUris: usedUris,
      );
      if (match == null) {
        return clock.difference(job.queuedAt) >= notFoundGrace
            ? RecordingOutcome.notFound
            : RecordingOutcome.notFoundYet;
      }

      final fileName = '${job.dialAttemptId}.${match.extension}';
      cachedPath = await finder.copyToCache(match.file.uri, fileName);
      final storagePath = '$uid/$fileName';

      await backend.upload(storagePath, cachedPath, match.mimeType);
      await backend.attach({
        'p_dial_attempt_id': job.dialAttemptId,
        'p_storage_path': storagePath,
        'p_mime_type': match.mimeType,
        'p_size_bytes': match.file.sizeBytes,
        'p_duration_seconds': match.file.durationMs > 0
            ? (match.file.durationMs / 1000).round()
            : null,
        'p_recorded_at': match.file.dateAdded.toIso8601String(),
        'p_match_method': match.matchMethod,
        'p_source_path': match.file.sourcePath,
      });
      onUploaded?.call(match.file.uri);
      return RecordingOutcome.uploaded;
    } on MissingPluginException {
      // Running where the native bridge is not registered (background isolate).
      return RecordingOutcome.retryLater;
    } on PlatformException catch (e) {
      job.lastError = e.message ?? e.code;
      return e.code == 'NO_PERMISSION'
          ? RecordingOutcome.noPermission
          : RecordingOutcome.retryLater;
    } catch (e) {
      job.lastError = e.toString();
      return classifyServerError(job.lastError!);
    } finally {
      if (cachedPath != null) await finder.deleteCached(cachedPath);
    }
  }

  static RecordingOutcome classifyServerError(String error) {
    final err = error.toLowerCase();
    if (err.contains('call_not_submitted')) return RecordingOutcome.waitingForCall;
    if (err.contains('recording_disabled')) return RecordingOutcome.disabled;
    if (err.contains('dial attempt not found') ||
        err.contains('invalid storage path') ||
        err.contains('invalid match method') ||
        err.contains('must be an audio file') ||
        err.contains('file is empty') ||
        err.contains('row-level security') ||
        err.contains('permission denied') ||
        err.contains('payload too large') ||
        err.contains('exceeded the maximum allowed size') ||
        (err.contains('mime type') && err.contains('not supported'))) {
      return RecordingOutcome.rejected;
    }
    return RecordingOutcome.retryLater;
  }
}

/// Small persistent queue of recording uploads (SharedPreferences).
class CallRecordingQueue {
  static const String _queueKey = 'pending_call_recording_queue';
  static const String _usedUrisKey = 'uploaded_call_recording_uris';
  static const Duration maxAge = Duration(hours: 72);
  static const int maxAttempts = 40;
  static const int _usedUrisToRemember = 300;

  static bool _running = false;

  final CallRecordingUploader uploader;
  final Future<SharedPreferences> Function() _prefs;

  CallRecordingQueue({
    required this.uploader,
    Future<SharedPreferences> Function()? prefs,
  }) : _prefs = prefs ?? SharedPreferences.getInstance;

  Future<void> enqueue(RecordingJob job) async {
    final prefs = await _prefs();
    final jobs = _read(prefs)
      ..removeWhere((j) => j.dialAttemptId == job.dialAttemptId)
      ..add(job);
    await _write(prefs, jobs);
  }

  Future<int> pendingCount() async => _read(await _prefs()).length;

  static bool hasPending(SharedPreferences prefs) =>
      (prefs.getStringList(_queueKey) ?? const <String>[]).isNotEmpty;

  /// Tries every queued job once. Returns the outcome of the most recent call's
  /// job (the newest one processed), for the caller-facing status line.
  Future<RecordingOutcome?> process({DateTime? now}) async {
    if (_running) return null;
    _running = true;
    try {
      final prefs = await _prefs();
      final jobs = _read(prefs);
      if (jobs.isEmpty) return null;

      final clock = (now ?? DateTime.now()).toUtc();
      final used = (prefs.getStringList(_usedUrisKey) ?? const <String>[]).toList();
      final keep = <RecordingJob>[];
      RecordingOutcome? newest;
      DateTime? newestAt;

      for (final job in jobs) {
        if (clock.difference(job.queuedAt) > maxAge ||
            job.attempts >= maxAttempts) {
          continue; // give up quietly
        }
        final outcome = await uploader.process(
          job,
          usedUris: used.toSet(),
          onUploaded: used.add,
          now: clock,
        );
        if (!outcome.isFinal) {
          if (outcome != RecordingOutcome.noPermission) job.attempts += 1;
          keep.add(job);
        }
        if (newestAt == null || job.callStartedAt.isAfter(newestAt)) {
          newestAt = job.callStartedAt;
          newest = outcome;
        }
      }

      await _write(prefs, keep);
      final trimmed = used.length > _usedUrisToRemember
          ? used.sublist(used.length - _usedUrisToRemember)
          : used;
      await prefs.setStringList(_usedUrisKey, trimmed);
      return newest;
    } finally {
      _running = false;
    }
  }

  List<RecordingJob> _read(SharedPreferences prefs) {
    final out = <RecordingJob>[];
    for (final raw in prefs.getStringList(_queueKey) ?? const <String>[]) {
      try {
        out.add(RecordingJob.fromJson(
            Map<String, dynamic>.from(jsonDecode(raw) as Map)));
      } catch (_) {
        // corrupt entry: drop
      }
    }
    return out;
  }

  Future<void> _write(SharedPreferences prefs, List<RecordingJob> jobs) =>
      prefs.setStringList(
          _queueKey, jobs.map((j) => jsonEncode(j.toJson())).toList());
}

/// Picks the phone dialer's recording that belongs to one lead call.
///
/// Android does not let third-party apps record calls, so recordings come from
/// the phone's own dialer (automatic call recording). The native side lists the
/// audio files saved in a short window around the call; this file decides which
/// one (if any) is the recording of THAT call. It is deliberately strict:
///   * only files in a call-recording folder or named like a call recording,
///     never WhatsApp/Telegram voice notes, music, ringtones etc.;
///   * only files saved between 2 minutes before the call and 15 minutes after;
///   * never a file whose name contains a different phone number (another call);
///   * and the lead's number must be in the file name, or the recording length
///     must fit the call log's talk time.
library;

class DeviceRecordingFile {
  final String uri;
  final String displayName;
  final String relativePath;
  final int sizeBytes;
  final int durationMs;
  final String mimeType;
  final DateTime dateAdded;
  final DateTime dateModified;

  const DeviceRecordingFile({
    required this.uri,
    required this.displayName,
    required this.relativePath,
    required this.sizeBytes,
    required this.durationMs,
    required this.mimeType,
    required this.dateAdded,
    required this.dateModified,
  });

  factory DeviceRecordingFile.fromMap(Map<dynamic, dynamic> map) {
    int asInt(Object? v) => (v as num?)?.toInt() ?? 0;
    return DeviceRecordingFile(
      uri: map['uri'] as String? ?? '',
      displayName: map['displayName'] as String? ?? '',
      relativePath: map['relativePath'] as String? ?? '',
      sizeBytes: asInt(map['sizeBytes']),
      durationMs: asInt(map['durationMs']),
      mimeType: map['mimeType'] as String? ?? '',
      dateAdded: DateTime.fromMillisecondsSinceEpoch(asInt(map['dateAddedMs']),
          isUtc: true),
      dateModified: DateTime.fromMillisecondsSinceEpoch(
          asInt(map['dateModifiedMs']),
          isUtc: true),
    );
  }

  String get extension {
    final dot = displayName.lastIndexOf('.');
    if (dot < 0 || dot == displayName.length - 1) return '';
    return displayName.substring(dot + 1).toLowerCase();
  }

  /// Folder + name, for diagnostics on the owner side.
  String get sourcePath => '$relativePath$displayName';
}

class RecordingMatch {
  final DeviceRecordingFile file;

  /// 'number_in_name' or 'time_and_duration' (stored with the recording).
  final String matchMethod;
  final String extension;
  final String mimeType;

  const RecordingMatch({
    required this.file,
    required this.matchMethod,
    required this.extension,
    required this.mimeType,
  });
}

class CallRecordingMatcher {
  CallRecordingMatcher._();

  /// How far around the call to look. Some dialers create the file when the
  /// call starts, others only when it ends or after post-processing.
  static const Duration windowBefore = Duration(minutes: 2);
  static const Duration windowAfter = Duration(minutes: 15);

  /// Recording may start at dial (includes ringing) or at answer.
  static const int durationToleranceBelowSecs = 5;
  static const int durationToleranceAboveSecs = 90;

  /// Audio formats dialers save, mapped to the type stored and served.
  static const Map<String, String> supportedTypes = {
    'm4a': 'audio/mp4',
    'mp4': 'audio/mp4',
    'aac': 'audio/aac',
    'amr': 'audio/amr',
    'awb': 'audio/amr-wb',
    '3gp': 'audio/3gpp',
    '3gpp': 'audio/3gpp',
    'mp3': 'audio/mpeg',
    'wav': 'audio/wav',
    'ogg': 'audio/ogg',
    'opus': 'audio/ogg',
    'flac': 'audio/flac',
  };

  // Samsung "Recordings/Call/", Xiaomi "MIUI/sound_recorder/call_rec/",
  // Oppo/Realme/OnePlus "Music/Recordings/Call Recordings/", Vivo "Record/Call/",
  // older OnePlus "Record/PhoneRecord/", Huawei "Sounds/CallRecord/".
  static final RegExp _callRecordingHint =
      RegExp(r'call|phone_?record|tel_?record', caseSensitive: false);

  static final RegExp _notACallRecording = RegExp(
    r'whatsapp|telegram|signal|viber|skype|ringtone|notification|alarm|podcast|voice[ _]?notes?|audiobook',
    caseSensitive: false,
  );

  static DateTime windowStart(DateTime callStartedAt) =>
      callStartedAt.toUtc().subtract(windowBefore);

  static DateTime windowEnd(DateTime callStartedAt, int talkSecs) => callStartedAt
      .toUtc()
      .add(Duration(seconds: talkSecs < 0 ? 0 : talkSecs))
      .add(windowAfter);

  static bool looksLikeCallRecording(DeviceRecordingFile f) {
    final location = '${f.relativePath}/${f.displayName}';
    return _callRecordingHint.hasMatch(location) &&
        !_notACallRecording.hasMatch(location);
  }

  /// Digit runs in a file name, with spaces/dashes/brackets/dots between digits
  /// removed ("+91 98765-43210" -> "919876543210").
  static List<String> digitRuns(String name) {
    final joined = name.replaceAllMapped(
      RegExp(r'(\d)[\s\-().]+(?=\d)'),
      (m) => m.group(1)!,
    );
    return RegExp(r'\d+').allMatches(joined).map((m) => m.group(0)!).toList();
  }

  /// True for a digit run that is an Indian phone number (not a date/time).
  static bool _isPhoneLike(String run) {
    if (run.length == 10) return RegExp(r'^[6-9]').hasMatch(run);
    if (run.length == 11) return RegExp(r'^0[6-9]').hasMatch(run);
    if (run.length == 12) return RegExp(r'^91[6-9]').hasMatch(run);
    if (run.length == 13) return RegExp(r'^091[6-9]').hasMatch(run);
    return false;
  }

  static String? _last10(String phone) {
    final digits = phone.replaceAll(RegExp(r'\D'), '');
    return digits.length >= 10 ? digits.substring(digits.length - 10) : null;
  }

  /// Returns the best recording for the call, or null when none fits.
  /// [excludeUris] are files already used for other calls.
  static RecordingMatch? pick({
    required List<DeviceRecordingFile> files,
    required String leadPhoneE164,
    required DateTime callStartedAt,
    required int talkSecs,
    Set<String> excludeUris = const {},
  }) {
    final lead10 = _last10(leadPhoneE164);
    if (lead10 == null || talkSecs <= 0) return null;

    final start = callStartedAt.toUtc();
    final end = start.add(Duration(seconds: talkSecs));
    final from = windowStart(start);
    final to = windowEnd(start, talkSecs);

    RecordingMatch? best;
    var bestScore = -1 << 40;

    for (final f in files) {
      if (f.uri.isEmpty || excludeUris.contains(f.uri) || f.sizeBytes <= 0) {
        continue;
      }
      final ext = f.extension;
      var mime = supportedTypes[ext];
      if (mime == null && f.mimeType.startsWith('audio/') && ext.isNotEmpty) {
        mime = f.mimeType;
      }
      // The server only accepts short alphanumeric extensions in storage paths.
      if (mime == null || !RegExp(r'^[a-z0-9]{1,5}$').hasMatch(ext)) continue;
      if (!looksLikeCallRecording(f)) continue;

      bool inWindow(DateTime t) => !t.isBefore(from) && !t.isAfter(to);
      if (!inWindow(f.dateAdded) && !inWindow(f.dateModified)) continue;

      final runs = digitRuns(f.displayName);
      final numberMatch = runs.any((r) => r.contains(lead10));
      final otherNumber =
          runs.any((r) => _isPhoneLike(r) && !r.contains(lead10));
      if (otherNumber) continue; // the recording of some other call

      final recSecs = f.durationMs ~/ 1000;
      final durationMatch = f.durationMs > 0 &&
          recSecs >= talkSecs - durationToleranceBelowSecs &&
          recSecs <= talkSecs + durationToleranceAboveSecs;

      if (!numberMatch && !durationMatch) continue;

      final gaps = [
        f.dateAdded.difference(start).inSeconds.abs(),
        f.dateAdded.difference(end).inSeconds.abs(),
        f.dateModified.difference(end).inSeconds.abs(),
      ]..sort();
      final score =
          (numberMatch ? 100000 : 0) + (durationMatch ? 50000 : 0) - gaps.first;

      if (score > bestScore) {
        bestScore = score;
        best = RecordingMatch(
          file: f,
          matchMethod: numberMatch ? 'number_in_name' : 'time_and_duration',
          extension: ext,
          mimeType: mime,
        );
      }
    }
    return best;
  }
}

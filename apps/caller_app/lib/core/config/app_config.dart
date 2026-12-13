/// Global configuration for the Zion Call Tracker Android App
class AppConfig {
  AppConfig._();

  static const String appName = 'Zion Call Tracker';
  static const String appVersion = '1.0.0';

  // Live Supabase project credentials (zion-call-tracker project).
  // The publishable/anon key is safe to ship in the client: it only grants the
  // anon role, and every table is protected by Row Level Security.
  static const String supabaseUrl = 'https://eejufxqadowcrclzhyyl.supabase.co';
  static const String supabaseAnonKey =
      'sb_publishable_2pMjvV-bf7_eZ0K8mjyrnQ_F91v0K7w';

  // Verification & calling rules (§1.1 & §5.1)
  static const String defaultCountry = 'IN';
  static const String defaultCountryCode = '+91';

  /// Minimum talk time in seconds to count as a verified "connected" call (§5.1)
  static const int minConnectedDurationSecs = 10;

  /// Call-log detection retry window after dialing (§5.3)
  static const Duration callLogPollWindow = Duration(seconds: 15);
  static const Duration callLogPollInterval = Duration(seconds: 2);
}

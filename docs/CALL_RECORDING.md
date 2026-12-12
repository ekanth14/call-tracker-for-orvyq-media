# Call Recordings

Owners can listen to the recording of each lead call from the admin portal: on the **Call Log** page and in each caller's **Recent calls** on the **Live Dashboard**.

## How it works

Android (version 10 and later) does not let any third-party app record phone calls. So the caller app does **not** record anything itself. It uses the recording that the phone's **own dialer** makes:

1. The caller turns on automatic call recording in their phone's dialer, once.
2. They call a lead from the app as usual and submit the post-call notes.
3. The app finds the dialer's recording of **that call** and uploads it to the private `call-recordings` storage bucket, in the caller's own folder.
4. The server attaches it to the call (`attach_call_recording`). It refuses files for other callers' calls, for calls whose notes aren't submitted, or files that aren't in storage.
5. In the portal, pressing **Play** asks the server (`/api/recordings/[id]`) for a 10-minute link. The server checks that you are an owner, and writes every play to `call_recording_access_log`.

### Which file is used

The app only considers audio saved **between 2 minutes before and 15 minutes after** the call, in a call-recording folder or with a call-recording file name. It uses a file only if:
- its name contains the lead's number, **or**
- its length fits the call-log talk time (recordings may include ringing, so up to 90 s longer).

It never uses a file whose name contains **another** phone number, a file already used for another call, or WhatsApp/Telegram voice notes, music, ringtones and similar. Calls with no talk time (not connected), manual entries without a call-log match, and calls made while off duty are never matched.

Each recording stores how it was matched (**Matched by lead number** or **Matched by call time and length**), shown in the player's tooltip.

## Phone support

| Phone | Built-in recorder | Works |
|---|---|---|
| Samsung (One UI) | Phone → ⋮ → Settings → Record calls → Auto record calls | Yes (saves `.m4a` to `Recordings/Call/`) |
| Xiaomi / Redmi / Poco (MIUI dialer) | Phone → Settings → Call recording → Record calls automatically | Yes (`MIUI/sound_recorder/call_rec/`) |
| Realme / Oppo / OnePlus (ColorOS dialer) | Phone → Settings → Call recording → Auto-record | Yes (`Music/Recordings/Call Recordings/`) |
| Vivo / iQOO | Phone → Settings → Call recording → Auto record | Yes (`Recordings/Record/Call/` or similar) |
| Phones using **Google's Phone app** (Pixel, Motorola, Nokia, some Xiaomi/OnePlus models) | Google keeps recordings inside its own app | **No.** Other apps can't read them |
| iPhone (iOS web app) | iOS has no call recording | **No** |

Menu names differ between models and versions. If no recording is found 30 minutes after a call, the caller sees *"No recording found for your last call. Turn on automatic call recording in your Phone app."*

Some phones save **AMR/3GP** files. Browsers can't play those, so the portal shows **Download AMR** instead of Play; open the file in VLC or another media player.

## Turning it on or off

- The **Recording: On/Off** switch on the Call Log page controls it for everyone (`set_call_recording_settings`, owner only).
- While it's off, phones stop uploading, storage refuses new files, and existing recordings stay playable until they expire.
- Callers must accept the updated consent screen (shown once after updating the app) before using the app.

## Legal notice to customers

Recording calls is generally lawful for a party to the call in India, but Orvyqmedia must tell customers. Under the Digital Personal Data Protection Act, 2023, people must be notified before their personal data is processed. While recording is on, the app shows callers this reminder during every call:

> "This call is recorded for quality and training."

Callers must say it at the start of each call. Get your own legal advice for your situation and for any customers outside India.

## Retention

Recordings are kept for `settings.call_recording.retention_days` (default **90**). Delete expired recordings daily:

```bash
npm run purge:recordings            # uses the configured retention
npm run purge:recordings -- --dry-run
npm run purge:recordings -- --days=30
```

This uses `SUPABASE_SERVICE_ROLE_KEY`. It deletes the audio and the database row for expired recordings, and also any uploaded file that was never attached to a call within 2 days. Schedule it with cron (or any scheduler) on a machine that has the env file.

## Deploying

1. Apply `supabase/migrations/20261212000003_call_recordings.sql` (also appended to `combined_migrations.sql`). It creates the private `call-recordings` bucket (50 MB per file, audio only), the `call_recordings` and `call_recording_access_log` tables, and the RPCs.
2. Make sure the web portal has `SUPABASE_SERVICE_ROLE_KEY` set (the playback route needs it), then redeploy.
3. Rebuild and redistribute the Android APK. It adds the "Music and audio" permission and the new consent.
4. Ask callers to turn on automatic call recording in their Phone app (`docs/CALLER_ONBOARDING_GUIDE.md`, section 3a).

## Limits

- Uploads run while the app is open: right after each call, at clock-in, when the app starts, and on **Sync now** in the health screen. A recording whose call proof was queued offline uploads once that proof has synced (retried for up to 72 hours).
- There is no live listening. Calls go through the caller's SIM, so audio is only available after the call ends.
- For phones without a usable recorder, live listening, or recording on iPhone, the calls would have to go through a cloud telephony provider (for example Exotel or Knowlarity bridge calling, as in `docs/ARCHITECTURE.md`). That records on the provider's side and costs per minute.

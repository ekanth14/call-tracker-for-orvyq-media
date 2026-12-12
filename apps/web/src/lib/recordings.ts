// Call recordings: shared types and helpers for the admin portal.
// Audio files live in the private 'call-recordings' bucket; the browser never
// reads them directly. /api/recordings/[id] checks the owner role, signs a
// short-lived URL and logs who listened.

export type RecordingMatchMethod = "number_in_name" | "time_and_duration";

export interface CallRecordingSummary {
  id: string;
  call_id: string;
  duration_seconds: number | null;
  mime_type: string;
  size_bytes: number;
  match_method: RecordingMatchMethod;
  created_at: string;
}

/** Columns to select from call_recordings (or to embed under calls). */
export const RECORDING_COLUMNS =
  "id, call_id, duration_seconds, mime_type, size_bytes, match_method, created_at";

/** How long a signed playback link stays valid. */
export const SIGNED_URL_TTL_SECONDS = 600;

export interface RecordingSettings {
  enabled: boolean;
  retention_days: number;
}

export const DEFAULT_RECORDING_SETTINGS: RecordingSettings = {
  enabled: false,
  retention_days: 90,
};

export function parseRecordingSettings(value: unknown): RecordingSettings {
  if (!value || typeof value !== "object") return DEFAULT_RECORDING_SETTINGS;
  const v = value as { enabled?: unknown; retention_days?: unknown };
  const days = Number(v.retention_days);
  return {
    enabled: v.enabled === true,
    retention_days: Number.isInteger(days) && days > 0 ? days : DEFAULT_RECORDING_SETTINGS.retention_days,
  };
}

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export const isUuid = (s: string | null | undefined): s is string => !!s && UUID_RE.test(s);

export function indexByCallId(rows: CallRecordingSummary[] | null | undefined): Record<string, CallRecordingSummary> {
  const out: Record<string, CallRecordingSummary> = {};
  for (const r of rows ?? []) out[r.call_id] = r;
  return out;
}

export function formatBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes <= 0) return "0 KB";
  if (bytes < 1024 * 1024) return `${Math.max(1, Math.round(bytes / 1024))} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

export function formatRecordingLength(seconds: number | null | undefined): string {
  if (seconds == null || !Number.isFinite(seconds) || seconds < 0) return "—";
  const s = Math.round(seconds);
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const r = s % 60;
  const mm = h > 0 ? String(m).padStart(2, "0") : String(m);
  return `${h > 0 ? `${h}:` : ""}${mm}:${String(r).padStart(2, "0")}`;
}

const FORMAT_LABEL: Record<string, string> = {
  "audio/mp4": "M4A",
  "audio/x-m4a": "M4A",
  "audio/m4a": "M4A",
  "audio/aac": "AAC",
  "audio/mpeg": "MP3",
  "audio/mp3": "MP3",
  "audio/wav": "WAV",
  "audio/x-wav": "WAV",
  "audio/ogg": "OGG",
  "audio/opus": "Opus",
  "audio/flac": "FLAC",
  "audio/amr": "AMR",
  "audio/amr-wb": "AMR-WB",
  "audio/3gpp": "3GP",
};

export function recordingFormatLabel(mime: string): string {
  return FORMAT_LABEL[mime.toLowerCase()] ?? (mime.split("/")[1]?.toUpperCase() || "Audio");
}

// Formats some phones save that desktop browsers cannot play (AMR narrow/wide band).
const BROWSER_UNPLAYABLE = new Set(["audio/amr", "audio/amr-wb", "audio/3gpp"]);

/**
 * Whether this browser can play the recording inline. Pass the result of
 * HTMLAudioElement.canPlayType when available; otherwise falls back to a list.
 */
export function canPlayInBrowser(mime: string, canPlayType?: (mime: string) => string): boolean {
  const type = mime.toLowerCase();
  if (canPlayType) {
    try {
      const answer = canPlayType(type);
      if (answer === "probably" || answer === "maybe") return true;
      // Some browsers answer "" for the audio/mp4 alias but play audio/x-m4a.
      if (type === "audio/mp4" && canPlayType("audio/x-m4a") !== "") return true;
      return false;
    } catch {
      // fall through to the static list
    }
  }
  return !BROWSER_UNPLAYABLE.has(type);
}

export const MATCH_METHOD_LABEL: Record<RecordingMatchMethod, string> = {
  number_in_name: "Matched by lead number",
  time_and_duration: "Matched by call time and length",
};

export type RecordingLoader = (
  callIds: string[]
) => PromiseLike<{ data: unknown[] | null; error: { message: string } | null }>;

/**
 * Loads recordings for the given calls, in chunks so the request URL stays short.
 * Returns what it has (never throws) if recordings are not set up yet.
 *
 *   fetchRecordingsForCalls(
 *     (ids) => supabase.from("call_recordings").select(RECORDING_COLUMNS).in("call_id", ids),
 *     callIds
 *   )
 */
export async function fetchRecordingsForCalls(
  load: RecordingLoader,
  callIds: string[],
  chunkSize = 80
): Promise<Record<string, CallRecordingSummary>> {
  const ids = Array.from(new Set(callIds.filter(isUuid)));
  const rows: CallRecordingSummary[] = [];
  for (let i = 0; i < ids.length; i += chunkSize) {
    try {
      const { data, error } = await load(ids.slice(i, i + chunkSize));
      if (error) break;
      rows.push(...((data ?? []) as CallRecordingSummary[]));
    } catch {
      break;
    }
  }
  return indexByCallId(rows);
}

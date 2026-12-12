// On-duty location check-ins for the browser / iOS PWA caller app.
//
// Location is captured one time at clock-in and one time when a call proof is
// submitted. There is no watchPosition / continuous tracking.

// clock_in / call_proof: one-shot points captured by the caller apps.
// live: continuous on-duty points streamed by the Android app's foreground
// service while clocked in. The browser/iOS PWA caller only sends the two
// one-shot kinds; it never streams live.
export type LocationKind = "clock_in" | "call_proof" | "live";

export interface LocationFix {
  latitude: number;
  longitude: number;
  accuracyM: number | null;
  capturedAt: string; // ISO timestamp
}

export type LocationFailureReason =
  | "unsupported"
  | "permission_denied"
  | "unavailable"
  | "timeout";

export type LocationFixResult =
  | { ok: true; fix: LocationFix }
  | { ok: false; reason: LocationFailureReason };

export const LOCATION_FAILURE_MESSAGES: Record<LocationFailureReason, string> = {
  unsupported: "This browser does not support location, so your check-in was not recorded.",
  permission_denied: "Location permission denied. Your check-in location was not recorded.",
  unavailable: "Could not determine your location. Your check-in was not recorded.",
  timeout: "Location request timed out. Your check-in was not recorded.",
};

/** One-shot geolocation read. Never rejects. */
export function getCurrentFix(timeoutMs = 12000): Promise<LocationFixResult> {
  return new Promise((resolve) => {
    if (typeof navigator === "undefined" || !navigator.geolocation) {
      resolve({ ok: false, reason: "unsupported" });
      return;
    }
    navigator.geolocation.getCurrentPosition(
      (pos) =>
        resolve({
          ok: true,
          fix: {
            latitude: pos.coords.latitude,
            longitude: pos.coords.longitude,
            accuracyM: Number.isFinite(pos.coords.accuracy) ? pos.coords.accuracy : null,
            capturedAt: new Date().toISOString(),
          },
        }),
      (err) =>
        resolve({
          ok: false,
          reason:
            err.code === 1 // PERMISSION_DENIED
              ? "permission_denied"
              : err.code === 3 // TIMEOUT
                ? "timeout"
                : "unavailable",
        }),
      { enableHighAccuracy: true, timeout: timeoutMs, maximumAge: 60_000 }
    );
  });
}

/** Builds the argument object for the `record_caller_location` RPC. */
export function buildLocationRpcParams(
  kind: LocationKind,
  fix: LocationFix,
  dialAttemptId?: string | null
) {
  return {
    p_kind: kind,
    p_latitude: fix.latitude,
    p_longitude: fix.longitude,
    p_accuracy_m: fix.accuracyM,
    p_dial_attempt_id: kind === "call_proof" ? dialAttemptId ?? null : null,
    p_captured_at: fix.capturedAt,
    p_is_mocked: false, // browsers do not expose mock-provider status
  };
}

/** Minimal shape of the Supabase client used here (keeps this unit-testable). */
export interface RpcClient {
  rpc: (fn: string, args: Record<string, unknown>) => PromiseLike<{ error: { message: string } | null }>;
}

/**
 * Captures a fix and uploads it. Best-effort: resolves to a user-facing warning
 * string when the check-in could not be recorded, or null on success.
 */
export async function recordLocationCheckIn(
  client: RpcClient,
  kind: LocationKind,
  dialAttemptId?: string | null
): Promise<string | null> {
  const result = await getCurrentFix();
  if (!result.ok) return LOCATION_FAILURE_MESSAGES[result.reason];
  try {
    const { error } = await client.rpc(
      "record_caller_location",
      buildLocationRpcParams(kind, result.fix, dialAttemptId)
    );
    if (error) return "Location check-in could not be saved: " + error.message;
    return null;
  } catch (e: any) {
    return "Location check-in could not be saved: " + (e?.message ?? "network error");
  }
}

// ---------------------------------------------------------------------------
// Admin-side helpers
// ---------------------------------------------------------------------------

export function googleMapsUrl(lat: number, lng: number): string {
  return `https://www.google.com/maps?q=${lat},${lng}`;
}

export function timeAgo(iso: string, now = Date.now()): string {
  const secs = Math.max(0, Math.round((now - new Date(iso).getTime()) / 1000));
  if (secs < 60) return "just now";
  const mins = Math.floor(secs / 60);
  if (mins < 60) return `${mins} min ago`;
  const hrs = Math.floor(mins / 60);
  if (hrs < 24) return `${hrs} hr ago`;
  return `${Math.floor(hrs / 24)} d ago`;
}

export const KIND_LABEL: Record<LocationKind, string> = {
  clock_in: "Clock-in",
  call_proof: "Call proof",
  live: "Live",
};

import { describe, it, expect, vi, beforeEach } from "vitest";
import {
  CallRecordingSummary,
  canPlayInBrowser,
  fetchRecordingsForCalls,
  formatBytes,
  formatRecordingLength,
  indexByCallId,
  isUuid,
  parseRecordingSettings,
  recordingFormatLabel,
} from "../src/lib/recordings";

const rec = (callId: string, over: Partial<CallRecordingSummary> = {}): CallRecordingSummary => ({
  id: `rec-${callId}`,
  call_id: callId,
  duration_seconds: 172,
  mime_type: "audio/mp4",
  size_bytes: 320_000,
  match_method: "number_in_name",
  created_at: "2026-12-12T05:04:00Z",
  ...over,
});

const uuid = (n: number) => `00000000-0000-0000-0000-${String(n).padStart(12, "0")}`;

describe("recording helpers", () => {
  it("formats lengths and sizes", () => {
    expect(formatRecordingLength(172)).toBe("2:52");
    expect(formatRecordingLength(5)).toBe("0:05");
    expect(formatRecordingLength(3725)).toBe("1:02:05");
    expect(formatRecordingLength(null)).toBe("—");
    expect(formatBytes(320_000)).toBe("313 KB");
    expect(formatBytes(5 * 1024 * 1024)).toBe("5.0 MB");
    expect(formatBytes(0)).toBe("0 KB");
  });

  it("labels formats", () => {
    expect(recordingFormatLabel("audio/mp4")).toBe("M4A");
    expect(recordingFormatLabel("audio/amr")).toBe("AMR");
    expect(recordingFormatLabel("audio/x-custom")).toBe("X-CUSTOM");
  });

  it("knows which formats a browser can play", () => {
    expect(canPlayInBrowser("audio/mp4")).toBe(true);
    expect(canPlayInBrowser("audio/amr")).toBe(false);
    expect(canPlayInBrowser("audio/3gpp")).toBe(false);
    // Uses the browser's own answer when given
    expect(canPlayInBrowser("audio/amr", () => "maybe")).toBe(true);
    expect(canPlayInBrowser("audio/ogg", () => "")).toBe(false);
    expect(canPlayInBrowser("audio/mp4", (m) => (m === "audio/x-m4a" ? "maybe" : ""))).toBe(true);
  });

  it("reads the owner setting defensively", () => {
    expect(parseRecordingSettings({ enabled: true, retention_days: 30 })).toEqual({ enabled: true, retention_days: 30 });
    expect(parseRecordingSettings({ enabled: "yes" })).toEqual({ enabled: false, retention_days: 90 });
    expect(parseRecordingSettings(null)).toEqual({ enabled: false, retention_days: 90 });
  });

  it("validates ids", () => {
    expect(isUuid(uuid(1))).toBe(true);
    expect(isUuid("../../etc/passwd")).toBe(false);
    expect(isUuid(undefined)).toBe(false);
  });

  it("indexes recordings by call", () => {
    const map = indexByCallId([rec("a"), rec("b")]);
    expect(Object.keys(map)).toEqual(["a", "b"]);
    expect(indexByCallId(null)).toEqual({});
  });
});

describe("fetchRecordingsForCalls", () => {
  it("loads in chunks, skips bad and duplicate ids", async () => {
    const seen: string[][] = [];
    const ids = [uuid(1), uuid(2), uuid(3), uuid(2), "not-a-uuid"];
    const map = await fetchRecordingsForCalls(
      async (chunk) => {
        seen.push(chunk);
        return { data: chunk.filter((id) => id !== uuid(3)).map((id) => rec(id)), error: null };
      },
      ids,
      2
    );
    expect(seen).toEqual([[uuid(1), uuid(2)], [uuid(3)]]);
    expect(Object.keys(map).sort()).toEqual([uuid(1), uuid(2)]);
  });

  it("returns an empty map when recordings are not set up yet", async () => {
    const map = await fetchRecordingsForCalls(
      async () => ({ data: null, error: { message: 'relation "call_recordings" does not exist' } }),
      [uuid(1)]
    );
    expect(map).toEqual({});
  });

  it("never throws on a network failure", async () => {
    const map = await fetchRecordingsForCalls(async () => {
      throw new Error("fetch failed");
    }, [uuid(1)]);
    expect(map).toEqual({});
  });
});

// ---------------------------------------------------------------------------
// GET /api/recordings/[id]
// ---------------------------------------------------------------------------

const state = vi.hoisted(() => ({
  user: null as { id: string } | null,
  profile: null as { role: string; is_active: boolean } | null,
  recording: null as Record<string, string> | null,
  signError: null as { message: string } | null,
  logError: null as { message: string } | null,
  signCalls: [] as Array<{ path: string; ttl: number; opts: unknown }>,
  logged: [] as Array<Record<string, unknown>>,
}));

// The repo has no vitest alias for "@/"; serve the real helpers under that name.
vi.mock("@/lib/recordings", async () => await import("../src/lib/recordings"));

vi.mock("@/lib/supabase/server", () => ({
  createClient: async () => ({
    auth: { getUser: async () => ({ data: { user: state.user } }) },
  }),
}));

vi.mock("@/lib/supabase/admin", () => ({
  createAdminClient: () => ({
    from: (table: string) => {
      if (table === "call_recording_access_log") {
        return {
          insert: async (row: Record<string, unknown>) => {
            if (!state.logError) state.logged.push(row);
            return { error: state.logError };
          },
        };
      }
      const single = async () => ({
        data: table === "profiles" ? state.profile : state.recording,
        error: null,
      });
      return { select: () => ({ eq: () => ({ maybeSingle: single }) }) };
    },
    storage: {
      from: () => ({
        createSignedUrl: async (path: string, ttl: number, opts?: unknown) => {
          state.signCalls.push({ path, ttl, opts });
          return state.signError
            ? { data: null, error: state.signError }
            : { data: { signedUrl: `https://storage.example/${path}?token=t` }, error: null };
        },
      }),
    },
  }),
}));

describe("GET /api/recordings/[id]", () => {
  const RECORDING_ID = uuid(9);
  const call = async (id: string, query = "") => {
    const { GET } = await import("../src/app/api/recordings/[id]/route");
    const { NextRequest } = await import("next/server");
    const res = await GET(new NextRequest(`http://localhost/api/recordings/${id}${query}`), {
      params: Promise.resolve({ id }),
    });
    return { status: res.status, body: (await res.json()) as Record<string, unknown> };
  };

  beforeEach(() => {
    state.user = { id: uuid(1) };
    state.profile = { role: "owner", is_active: true };
    state.recording = {
      id: RECORDING_ID,
      call_id: uuid(5),
      storage_path: `${uuid(2)}/${uuid(7)}.m4a`,
      mime_type: "audio/mp4",
      caller_id: uuid(2),
      created_at: "2026-12-12T05:04:00Z",
    };
    state.signError = null;
    state.logError = null;
    state.signCalls = [];
    state.logged = [];
  });

  it("gives an owner a 10-minute link and logs the access", async () => {
    const { status, body } = await call(RECORDING_ID);
    expect(status).toBe(200);
    expect(body.url).toContain(`${uuid(2)}/${uuid(7)}.m4a`);
    expect(body.expires_in).toBe(600);
    expect(state.signCalls[0]).toMatchObject({ ttl: 600, opts: undefined });
    expect(state.logged).toEqual([{ recording_id: RECORDING_ID, call_id: uuid(5), accessed_by: uuid(1) }]);
  });

  it("download=1 signs a download link with a readable file name", async () => {
    await call(RECORDING_ID, "?download=1");
    expect(state.signCalls[0].opts).toEqual({ download: `call-2026-12-12-00000000.m4a` });
  });

  it("refuses callers, inactive owners and signed-out users", async () => {
    state.profile = { role: "caller", is_active: true };
    expect((await call(RECORDING_ID)).status).toBe(403);
    state.profile = { role: "owner", is_active: false };
    expect((await call(RECORDING_ID)).status).toBe(403);
    state.user = null;
    expect((await call(RECORDING_ID)).status).toBe(401);
    expect(state.signCalls).toHaveLength(0);
    expect(state.logged).toHaveLength(0);
  });

  it("rejects malformed ids before touching the database", async () => {
    expect((await call("..%2F..%2Fsecret")).status).toBe(400);
    expect(state.signCalls).toHaveLength(0);
  });

  it("404s for unknown recordings or missing files", async () => {
    state.recording = null;
    expect((await call(RECORDING_ID)).status).toBe(404);
    state.recording = { id: RECORDING_ID, call_id: uuid(5), storage_path: "x/y.m4a", mime_type: "audio/mp4", caller_id: uuid(2), created_at: "2026-12-12T05:04:00Z" };
    state.signError = { message: "Object not found" };
    expect((await call(RECORDING_ID)).status).toBe(404);
    expect(state.logged).toHaveLength(0);
  });

  it("does not hand out audio if the access log write fails", async () => {
    state.logError = { message: "insert failed" };
    const { status, body } = await call(RECORDING_ID);
    expect(status).toBe(500);
    expect(body.url).toBeUndefined();
  });
});

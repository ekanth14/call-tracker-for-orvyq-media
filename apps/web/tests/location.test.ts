import { describe, it, expect, vi, afterEach } from "vitest";
import {
  buildLocationRpcParams,
  recordLocationCheckIn,
  timeAgo,
  googleMapsUrl,
  LOCATION_FAILURE_MESSAGES,
} from "../src/lib/location";

const fix = {
  latitude: 12.9716,
  longitude: 77.5946,
  accuracyM: 12.5,
  capturedAt: "2026-12-12T08:00:00.000Z",
};

function stubGeolocation(impl: (ok: any, err: any) => void) {
  vi.stubGlobal("navigator", { geolocation: { getCurrentPosition: impl } });
}

afterEach(() => vi.unstubAllGlobals());

describe("location check-ins", () => {
  it("maps a fix to record_caller_location params", () => {
    expect(buildLocationRpcParams("clock_in", fix, "ignored")).toEqual({
      p_kind: "clock_in",
      p_latitude: 12.9716,
      p_longitude: 77.5946,
      p_accuracy_m: 12.5,
      p_dial_attempt_id: null, // clock_in never carries a dial attempt
      p_captured_at: fix.capturedAt,
      p_is_mocked: false,
    });
    expect(buildLocationRpcParams("call_proof", fix, "attempt-1").p_dial_attempt_id).toBe("attempt-1");
  });

  it("uploads a captured fix through the RPC", async () => {
    stubGeolocation((ok) =>
      ok({ coords: { latitude: 1.5, longitude: 2.5, accuracy: 7 } })
    );
    const rpc = vi.fn().mockResolvedValue({ error: null });
    const warning = await recordLocationCheckIn({ rpc }, "call_proof", "attempt-9");
    expect(warning).toBeNull();
    expect(rpc).toHaveBeenCalledOnce();
    const [fn, args] = rpc.mock.calls[0];
    expect(fn).toBe("record_caller_location");
    expect(args).toMatchObject({
      p_kind: "call_proof",
      p_latitude: 1.5,
      p_longitude: 2.5,
      p_accuracy_m: 7,
      p_dial_attempt_id: "attempt-9",
    });
  });

  it("reports a denied permission without calling the server", async () => {
    stubGeolocation((_ok, err) => err({ code: 1 }));
    const rpc = vi.fn();
    const warning = await recordLocationCheckIn({ rpc }, "clock_in");
    expect(warning).toBe(LOCATION_FAILURE_MESSAGES.permission_denied);
    expect(rpc).not.toHaveBeenCalled();
  });

  it("reports unsupported browsers", async () => {
    vi.stubGlobal("navigator", {});
    const warning = await recordLocationCheckIn({ rpc: vi.fn() }, "clock_in");
    expect(warning).toBe(LOCATION_FAILURE_MESSAGES.unsupported);
  });

  it("surfaces server errors instead of failing silently", async () => {
    stubGeolocation((ok) => ok({ coords: { latitude: 1, longitude: 1, accuracy: 5 } }));
    const rpc = vi.fn().mockResolvedValue({ error: { message: "NOT_CLOCKED_IN" } });
    const warning = await recordLocationCheckIn({ rpc }, "clock_in");
    expect(warning).toContain("NOT_CLOCKED_IN");
  });

  it("formats admin helpers", () => {
    const now = Date.parse("2026-12-12T09:00:00Z");
    expect(timeAgo("2026-12-12T08:59:50Z", now)).toBe("just now");
    expect(timeAgo("2026-12-12T08:30:00Z", now)).toBe("30 min ago");
    expect(timeAgo("2026-12-12T06:00:00Z", now)).toBe("3 hr ago");
    expect(googleMapsUrl(1.5, 2.5)).toBe("https://www.google.com/maps?q=1.5,2.5");
  });
});

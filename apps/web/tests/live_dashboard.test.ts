import { describe, it, expect } from "vitest";
import {
  TeamMember,
  compactNumber,
  connectRate,
  filterRoster,
  formatDuration,
  initials,
  locationFreshness,
  secondsSince,
  teamTotals,
} from "../src/lib/live-dashboard";

const NOW = Date.parse("2026-12-12T10:00:00Z");
const minsAgo = (m: number) => new Date(NOW - m * 60_000).toISOString();

function member(over: Partial<TeamMember>): TeamMember {
  return {
    caller_id: "id",
    full_name: "Test Caller",
    email: "t@example.com",
    mobile_e164: "+919800000000",
    role: "caller",
    is_active: true,
    status: "off_duty",
    session_started_at: null,
    active_seconds_today: 0,
    current_lead_name: null,
    current_dialed_at: null,
    calls_today: 0,
    connected_today: 0,
    interested_today: 0,
    talk_seconds_today: 0,
    last_call_at: null,
    open_flags: 0,
    location_kind: null,
    latitude: null,
    longitude: null,
    accuracy_m: null,
    is_mocked: null,
    location_captured_at: null,
    ...over,
  };
}

const team: TeamMember[] = [
  member({
    caller_id: "a", full_name: "Asha Rao", status: "on_call", calls_today: 2, connected_today: 2,
    talk_seconds_today: 283, location_captured_at: minsAgo(10), location_kind: "call_proof",
    latitude: 12.97, longitude: 77.6, is_mocked: false, open_flags: 1,
  }),
  member({
    caller_id: "v", full_name: "Vikram Shah", email: "vikram@example.com", status: "on_duty",
    location_captured_at: minsAgo(30), location_kind: "clock_in", latitude: 12.93, longitude: 77.62, is_mocked: true,
  }),
  member({ caller_id: "s", full_name: "Sam Stale", status: "on_duty", location_captured_at: minsAgo(180), is_mocked: false }),
  member({ caller_id: "n", full_name: "Nina NoFix", status: "on_duty" }),
  member({ caller_id: "m", full_name: "Meera Iyer", status: "off_duty", calls_today: 3, connected_today: 1, talk_seconds_today: 60 }),
  member({ caller_id: "r", full_name: "Rohit Das", status: "inactive", is_active: false }),
];

describe("live dashboard helpers", () => {
  it("formats durations compactly", () => {
    expect(formatDuration(5711)).toBe("1h 35m");
    expect(formatDuration(3600)).toBe("1h 00m");
    expect(formatDuration(245)).toBe("4m 05s");
    expect(formatDuration(38)).toBe("38s");
    expect(formatDuration(0)).toBe("0s");
    expect(formatDuration(null)).toBe("0s");
  });

  it("computes elapsed seconds and never goes negative", () => {
    expect(secondsSince(minsAgo(2), NOW)).toBe(120);
    expect(secondsSince(new Date(NOW + 5000).toISOString(), NOW)).toBe(0);
    expect(secondsSince(null, NOW)).toBe(0);
  });

  it("computes connect rate, null with no calls", () => {
    expect(connectRate(1, 3)).toBe(33);
    expect(connectRate(0, 0)).toBeNull();
  });

  it("classifies location freshness", () => {
    expect(locationFreshness(minsAgo(5), NOW)).toBe("fresh");
    expect(locationFreshness(minsAgo(90), NOW)).toBe("aging");
    expect(locationFreshness(minsAgo(121), NOW)).toBe("stale");
    expect(locationFreshness(null, NOW)).toBe("none");
  });

  it("totals the team and counts location alerts only for on-duty callers", () => {
    const t = teamTotals(team, NOW);
    expect(t.members).toBe(6);
    expect(t.active).toBe(5);
    expect(t.onDuty).toBe(4); // on_call counts as on duty
    expect(t.onCall).toBe(1);
    expect(t.calls).toBe(5);
    expect(t.connected).toBe(3);
    expect(t.talkSeconds).toBe(343);
    // Vikram (fake GPS), Sam (stale), Nina (no fix); Meera is off duty so not an alert
    expect(t.locationAlerts).toBe(3);
  });

  it("filters the roster by duty, attention and search", () => {
    const ids = (f: Parameters<typeof filterRoster>[1], q = "") => filterRoster(team, f, q, NOW).map((m) => m.caller_id);
    expect(ids("all")).toEqual(["a", "v", "s", "n", "m", "r"]);
    expect(ids("on_duty")).toEqual(["a", "v", "s", "n"]);
    expect(ids("off_duty")).toEqual(["m", "r"]);
    expect(ids("alerts")).toEqual(["a", "v", "s", "n"]); // a has an open flag
    expect(ids("all", "vikram@")).toEqual(["v"]);
    expect(ids("on_duty", "meera")).toEqual([]);
  });

  it("formats initials and compact numbers", () => {
    expect(initials("Asha Rao")).toBe("AR");
    expect(initials("madonna")).toBe("M");
    expect(compactNumber(1284)).toBe("1,284");
    expect(compactNumber(12900)).toBe("12.9K");
  });
});

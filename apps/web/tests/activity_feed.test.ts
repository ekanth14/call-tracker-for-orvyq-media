import { describe, it, expect } from "vitest";
import {
  ActivityEvent,
  ActivityType,
  activityMatchesFilter,
  countDeals,
  filterActivity,
} from "../src/lib/live-dashboard";

function ev(type: ActivityType, over: Partial<ActivityEvent> = {}): ActivityEvent {
  return {
    event_id: `${type}:${over.event_id ?? Math.random()}`,
    at: "2026-12-12T10:00:00Z",
    type,
    caller_id: "c1",
    caller_name: "Cal Caller",
    caller_phone: null,
    lead_name: "Priya",
    lead_company: null,
    lead_phone: null,
    outcome: type === "deal" ? "interested" : type === "call" ? "not_interested" : null,
    talk_secs: null,
    connected: null,
    note: null,
    call_id: null,
    recording: null,
    ...over,
  };
}

const feed: ActivityEvent[] = [
  ev("deal", { event_id: "1" }),
  ev("call", { event_id: "2" }),
  ev("recording", { event_id: "3" }),
  ev("clock_in", { event_id: "4" }),
  ev("clock_out", { event_id: "5" }),
  ev("deal", { event_id: "6" }),
];

describe("activity feed filters", () => {
  it("maps each type to the right data-type bucket", () => {
    expect(activityMatchesFilter("deal", "all")).toBe(true);
    expect(activityMatchesFilter("deal", "deal")).toBe(true);
    expect(activityMatchesFilter("call", "deal")).toBe(false);
    expect(activityMatchesFilter("recording", "recording")).toBe(true);
    // "shift" covers both clock in and clock out
    expect(activityMatchesFilter("clock_in", "shift")).toBe(true);
    expect(activityMatchesFilter("clock_out", "shift")).toBe(true);
    expect(activityMatchesFilter("call", "shift")).toBe(false);
  });

  it("filterActivity returns only matching events", () => {
    expect(filterActivity(feed, "all")).toHaveLength(6);
    expect(filterActivity(feed, "deal").map((e) => e.event_id)).toEqual(["1", "6"]);
    expect(filterActivity(feed, "call").map((e) => e.event_id)).toEqual(["2"]);
    expect(filterActivity(feed, "recording").map((e) => e.event_id)).toEqual(["3"]);
    expect(filterActivity(feed, "shift").map((e) => e.event_id)).toEqual(["4", "5"]);
  });

  it("counts deals across the whole feed (not the filtered view)", () => {
    expect(countDeals(feed)).toBe(2);
    expect(countDeals(filterActivity(feed, "call"))).toBe(0);
  });
});

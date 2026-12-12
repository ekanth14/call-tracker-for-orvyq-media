// Types and pure helpers for the admin Live Dashboard (/live).
// Data comes from the owner-only RPCs in 20261212000002_admin_live_dashboard.sql.

import type { LocationKind } from "./location";
import type { CallRecordingSummary } from "./recordings";

export type MemberStatus = "on_call" | "on_duty" | "off_duty" | "inactive";
export type Outcome = "interested" | "not_interested" | "not_connected";

/** One row of get_live_team_overview(). */
export interface TeamMember {
  caller_id: string;
  full_name: string;
  email: string | null;
  mobile_e164: string | null;
  role: string;
  is_active: boolean;
  status: MemberStatus;
  session_started_at: string | null;
  active_seconds_today: number;
  current_lead_name: string | null;
  current_dialed_at: string | null;
  calls_today: number;
  connected_today: number;
  interested_today: number;
  talk_seconds_today: number;
  last_call_at: string | null;
  open_flags: number;
  location_kind: LocationKind | null;
  latitude: number | null;
  longitude: number | null;
  accuracy_m: number | null;
  is_mocked: boolean | null;
  location_captured_at: string | null;
}

export interface LocationPoint {
  id?: string;
  kind: LocationKind;
  latitude: number;
  longitude: number;
  accuracy_m: number | null;
  is_mocked: boolean;
  captured_at: string;
}

export interface RecentCall {
  id: string;
  initiated_at: string;
  ended_at: string | null;
  talk_secs: number;
  source: "device_log" | "manual" | "provider";
  lead_name: string | null;
  lead_company: string | null;
  lead_phone: string | null;
  outcome: Outcome | null;
  connected: boolean | null;
  caller_claimed_connected: boolean | null;
  note: string | null;
  reasons: string[] | null;
  latitude: number | null;
  longitude: number | null;
  accuracy_m: number | null;
  is_mocked: boolean | null;
}

export interface DayStats {
  date: string;
  calls: number;
  connected: number;
  interested: number;
  talk_seconds: number;
  work_seconds: number;
}

/** The JSON returned by get_caller_live_details(caller_id). */
export interface CallerDetails {
  generated_at: string;
  timezone: string;
  workday: string;
  profile: {
    id: string;
    full_name: string;
    email: string | null;
    mobile_e164: string | null;
    mobile_verified_at: string | null;
    role: string;
    is_active: boolean;
    created_at: string;
  };
  duty: {
    is_on_duty: boolean;
    session_id: string | null;
    session_started_at: string | null;
    active_seconds_today: number;
    quota_target_seconds: number;
    sessions_today: { started_at: string; ended_at: string | null; is_active: boolean; duration_seconds: number }[];
  };
  current_call: {
    dial_attempt_id: string;
    dialed_at: string;
    lead_id: string;
    lead_name: string | null;
    lead_company: string | null;
    lead_phone: string | null;
  } | null;
  today: {
    calls: number;
    connected: number;
    interested: number;
    not_interested: number;
    not_connected: number;
    talk_seconds: number;
    device_verified: number;
    manual: number;
  };
  last_7_days: DayStats[];
  leads: { assigned_total: number; by_status: Record<string, number> };
  follow_ups: {
    open: number;
    overdue: number;
    upcoming: { id: string; due_at: string; type: string; lead_name: string | null; lead_company: string | null }[];
  };
  recent_calls: RecentCall[];
  locations_today: LocationPoint[];
  last_location: LocationPoint | null;
  flags: {
    open: number;
    recent: { id: string; rule_code: string; severity: string; status: string; created_at: string }[];
  };
  devices: {
    id: string;
    device_label: string | null;
    app_version: string | null;
    last_sync_at: string | null;
    permissions_ok: boolean;
  }[];
}

// ---------------------------------------------------------------------------
// Presentation metadata
// ---------------------------------------------------------------------------

export const STATUS_META: Record<
  MemberStatus,
  { label: string; badge: string; dot: string; marker: string }
> = {
  on_call: {
    label: "On a call",
    badge: "bg-indigo-50 text-indigo-700 border-indigo-200",
    dot: "bg-indigo-600",
    marker: "#4f46e5",
  },
  on_duty: {
    label: "On duty",
    badge: "bg-emerald-50 text-emerald-700 border-emerald-200",
    dot: "bg-emerald-500",
    marker: "#10b981",
  },
  off_duty: {
    label: "Off duty",
    badge: "bg-slate-50 text-slate-600 border-slate-200",
    dot: "bg-slate-400",
    marker: "#94a3b8",
  },
  inactive: {
    label: "Account disabled",
    badge: "bg-slate-50 text-slate-400 border-slate-200",
    dot: "bg-slate-300",
    marker: "#cbd5e1",
  },
};

export const MOCKED_MARKER = "#e11d48";

export const OUTCOME_META: Record<Outcome, { label: string; badge: string }> = {
  interested: { label: "Interested", badge: "bg-emerald-50 text-emerald-700 border-emerald-200" },
  not_interested: { label: "Not interested", badge: "bg-rose-50 text-rose-700 border-rose-200" },
  not_connected: { label: "Not connected", badge: "bg-slate-50 text-slate-600 border-slate-200" },
};

export const LEAD_STATUS_LABEL: Record<string, string> = {
  new: "New",
  assigned: "Assigned",
  in_progress: "In progress",
  called: "Called",
  interested: "Interested",
  not_interested: "Not interested",
  follow_up: "Follow-up",
  unreachable: "Unreachable",
  do_not_call: "Do not call",
};

// ---------------------------------------------------------------------------
// Formatting
// ---------------------------------------------------------------------------

/** 5711 -> "1h 35m", 245 -> "4m 05s", 38 -> "38s", 0 -> "0s" */
export function formatDuration(totalSeconds: number | null | undefined): string {
  const s = Math.max(0, Math.round(totalSeconds ?? 0));
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const sec = s % 60;
  if (h > 0) return `${h}h ${String(m).padStart(2, "0")}m`;
  if (m > 0) return `${m}m ${String(sec).padStart(2, "0")}s`;
  return `${sec}s`;
}

/** Seconds elapsed since an ISO timestamp (never negative). */
export function secondsSince(iso: string | null | undefined, now = Date.now()): number {
  if (!iso) return 0;
  return Math.max(0, Math.floor((now - new Date(iso).getTime()) / 1000));
}

/** Connected share as a whole percent; null when there were no calls. */
export function connectRate(connected: number, calls: number): number | null {
  if (!calls) return null;
  return Math.round((connected / calls) * 100);
}

export function initials(name: string): string {
  return name
    .split(/\s+/)
    .filter(Boolean)
    .slice(0, 2)
    .map((p) => p[0]!.toUpperCase())
    .join("");
}

/** Compact number for stat tiles: 1284 -> "1,284", 12900 -> "12.9K". */
export function compactNumber(n: number): string {
  if (Math.abs(n) >= 10_000) {
    return new Intl.NumberFormat("en", { notation: "compact", maximumFractionDigits: 1 }).format(n);
  }
  return new Intl.NumberFormat("en").format(n);
}

// ---------------------------------------------------------------------------
// Derived state
// ---------------------------------------------------------------------------

export type LocationFreshness = "fresh" | "aging" | "stale" | "none";

/**
 * How much to trust a caller's last reported position. On-duty callers stream
 * live points every few seconds, so a clocked-in caller with a stale position
 * usually means location permission was denied/revoked or the app was killed —
 * which the "needs attention" roster filter surfaces.
 */
export function locationFreshness(capturedAt: string | null | undefined, now = Date.now()): LocationFreshness {
  if (!capturedAt) return "none";
  const mins = secondsSince(capturedAt, now) / 60;
  if (mins <= 30) return "fresh";
  if (mins <= 120) return "aging";
  return "stale";
}

export interface TeamTotals {
  members: number;
  active: number;
  onDuty: number; // includes on_call
  onCall: number;
  calls: number;
  connected: number;
  talkSeconds: number;
  locationAlerts: number; // on duty with mocked GPS or no/stale position
}

export function teamTotals(rows: TeamMember[], now = Date.now()): TeamTotals {
  return rows.reduce<TeamTotals>(
    (t, r) => {
      const onDuty = r.status === "on_call" || r.status === "on_duty";
      const fresh = locationFreshness(r.location_captured_at, now);
      return {
        members: t.members + 1,
        active: t.active + (r.is_active ? 1 : 0),
        onDuty: t.onDuty + (onDuty ? 1 : 0),
        onCall: t.onCall + (r.status === "on_call" ? 1 : 0),
        calls: t.calls + r.calls_today,
        connected: t.connected + r.connected_today,
        talkSeconds: t.talkSeconds + r.talk_seconds_today,
        locationAlerts:
          t.locationAlerts + (onDuty && (r.is_mocked || fresh === "none" || fresh === "stale") ? 1 : 0),
      };
    },
    { members: 0, active: 0, onDuty: 0, onCall: 0, calls: 0, connected: 0, talkSeconds: 0, locationAlerts: 0 }
  );
}

// ---------------------------------------------------------------------------
// Team activity feed (get_recent_activity RPC)
// ---------------------------------------------------------------------------

export type ActivityType = "deal" | "call" | "recording" | "clock_in" | "clock_out";

/** One event from get_recent_activity(). */
export interface ActivityEvent {
  event_id: string;
  at: string;
  type: ActivityType;
  caller_id: string;
  caller_name: string;
  caller_phone: string | null;
  lead_name: string | null;
  lead_company: string | null;
  lead_phone: string | null;
  outcome: Outcome | null;
  talk_secs: number | null;
  connected: boolean | null;
  note: string | null;
  call_id: string | null;
  recording: CallRecordingSummary | null;
}

/** Data-type filter for the activity feed. "shift" covers clock in/out. */
export type ActivityFilter = "all" | "deal" | "call" | "recording" | "shift";

export const ACTIVITY_FILTERS: { id: ActivityFilter; label: string }[] = [
  { id: "all", label: "All" },
  { id: "deal", label: "Deals" },
  { id: "call", label: "Calls" },
  { id: "recording", label: "Recordings" },
  { id: "shift", label: "Shifts" },
];

/** Does an event belong to a data-type filter bucket? */
export function activityMatchesFilter(type: ActivityType, filter: ActivityFilter): boolean {
  switch (filter) {
    case "all":
      return true;
    case "shift":
      return type === "clock_in" || type === "clock_out";
    default:
      return type === filter;
  }
}

export function filterActivity(events: ActivityEvent[], filter: ActivityFilter): ActivityEvent[] {
  return events.filter((e) => activityMatchesFilter(e.type, filter));
}

/** Count of deal (interested) events in the feed — surfaced as an alert badge. */
export function countDeals(events: ActivityEvent[]): number {
  return events.reduce((n, e) => n + (e.type === "deal" ? 1 : 0), 0);
}

export type RosterFilter = "all" | "on_duty" | "off_duty" | "alerts";

export function filterRoster(rows: TeamMember[], filter: RosterFilter, query: string, now = Date.now()): TeamMember[] {
  const q = query.trim().toLowerCase();
  return rows.filter((r) => {
    if (q) {
      const hay = `${r.full_name} ${r.email ?? ""} ${r.mobile_e164 ?? ""}`.toLowerCase();
      if (!hay.includes(q)) return false;
    }
    const onDuty = r.status === "on_call" || r.status === "on_duty";
    switch (filter) {
      case "on_duty":
        return onDuty;
      case "off_duty":
        return !onDuty;
      case "alerts": {
        const fresh = locationFreshness(r.location_captured_at, now);
        return Boolean(r.is_mocked) || r.open_flags > 0 || (onDuty && (fresh === "none" || fresh === "stale"));
      }
      default:
        return true;
    }
  });
}

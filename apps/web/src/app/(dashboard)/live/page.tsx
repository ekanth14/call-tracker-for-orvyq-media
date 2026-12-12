"use client";

import React, { useCallback, useEffect, useMemo, useRef, useState } from "react";
import dynamic from "next/dynamic";
import { createClient } from "@/lib/supabase/client";
import { KIND_LABEL, timeAgo } from "@/lib/location";
import {
  ActivityEvent,
  ActivityFilter,
  CallerDetails,
  RosterFilter,
  STATUS_META,
  TeamMember,
  compactNumber,
  connectRate,
  filterRoster,
  formatDuration,
  initials,
  locationFreshness,
  secondsSince,
  teamTotals,
} from "@/lib/live-dashboard";
import CallerDetailPanel, { StatusBadge } from "@/components/live/CallerDetailPanel";
import ActivityFeed from "@/components/live/ActivityFeed";
import type { MapFocus } from "@/components/live/LiveMap";
import { AlertTriangle, Clock, Loader2, MapPinOff, Radio, RefreshCw, Search, ShieldCheck } from "lucide-react";

// Leaflet needs `window`: render the map on the client only.
const LiveMap = dynamic(() => import("@/components/live/LiveMap"), {
  ssr: false,
  loading: () => (
    <div className="h-full w-full flex items-center justify-center text-slate-400">
      <Loader2 className="h-5 w-5 animate-spin" />
    </div>
  ),
});

const POLL_MS = 15_000;
const NO_TRAIL: never[] = [];

const FILTERS: { key: RosterFilter; label: string }[] = [
  { key: "all", label: "All" },
  { key: "on_duty", label: "On duty" },
  { key: "off_duty", label: "Off duty" },
  { key: "alerts", label: "Needs attention" },
];

function StatTile({ label, value, hint }: { label: string; value: React.ReactNode; hint?: React.ReactNode }) {
  return (
    <div className="bg-white p-4 rounded-2xl border border-slate-200/80 shadow-sm">
      <div className="text-xs font-medium text-slate-500">{label}</div>
      <div className="mt-1 text-2xl font-semibold text-slate-900">{value}</div>
      {hint && <div className="mt-0.5 text-[11px] text-slate-400">{hint}</div>}
    </div>
  );
}

export default function LiveDashboardPage() {
  const supabase = useMemo(() => createClient(), []);

  const [members, setMembers] = useState<TeamMember[]>([]);
  const [overviewLoading, setOverviewLoading] = useState(true);
  const [overviewError, setOverviewError] = useState<string | null>(null);
  const [live, setLive] = useState(false);
  const [lastUpdated, setLastUpdated] = useState<Date | null>(null);

  const [selectedId, setSelectedId] = useState<string | null>(null);
  const [details, setDetails] = useState<CallerDetails | null>(null);
  const [detailsLoading, setDetailsLoading] = useState(false);
  const [detailsError, setDetailsError] = useState<string | null>(null);

  const [filter, setFilter] = useState<RosterFilter>("all");
  const [query, setQuery] = useState("");

  const [activity, setActivity] = useState<ActivityEvent[]>([]);
  const [activityFilter, setActivityFilter] = useState<ActivityFilter>("all");
  const [activityLoading, setActivityLoading] = useState(true);
  const [focus, setFocus] = useState<MapFocus | null>(null);
  const [now, setNow] = useState(() => Date.now());

  const selectedRef = useRef<string | null>(null);
  selectedRef.current = selectedId;
  const detailsReq = useRef(0);
  const mapSectionRef = useRef<HTMLDivElement | null>(null);

  // ---- data loading -------------------------------------------------------

  const fetchOverview = useCallback(async () => {
    const { data, error } = await supabase.rpc("get_live_team_overview");
    if (error) {
      setOverviewError(error.message);
    } else {
      setOverviewError(null);
      setMembers((data ?? []) as TeamMember[]);
      setLastUpdated(new Date());
    }
    setOverviewLoading(false);
  }, [supabase]);

  const fetchDetails = useCallback(
    async (callerId: string) => {
      const req = ++detailsReq.current;
      setDetailsLoading(true);
      const { data, error } = await supabase.rpc("get_caller_live_details", { p_caller_id: callerId });
      if (req !== detailsReq.current) return; // a newer request superseded this one
      if (error) {
        setDetailsError(error.message);
      } else {
        setDetailsError(null);
        setDetails((data ?? null) as CallerDetails | null);
      }
      setDetailsLoading(false);
    },
    [supabase]
  );

  const fetchActivity = useCallback(async () => {
    const { data, error } = await supabase.rpc("get_recent_activity");
    if (!error) setActivity((data ?? []) as ActivityEvent[]);
    setActivityLoading(false);
  }, [supabase]);

  // Initial load, realtime location inserts, and a steady poll for clock-ins,
  // clock-outs and call starts (which do not write location rows).
  useEffect(() => {
    fetchOverview();
    fetchActivity();

    const refetchActivity = () => fetchActivity();

    const channel = supabase
      .channel("live-dashboard-locations")
      .on("postgres_changes", { event: "INSERT", schema: "public", table: "caller_locations" }, (payload) => {
        fetchOverview();
        const callerId = (payload.new as { caller_id?: string })?.caller_id;
        if (callerId && callerId === selectedRef.current) fetchDetails(callerId);
      })
      // Activity sources: a new disposition is a completed call (or a deal), a
      // recording becoming available, and shift starts/ends. Any of these
      // refreshes the feed (and the overview, for clock-in/out).
      .on("postgres_changes", { event: "INSERT", schema: "public", table: "dispositions" }, refetchActivity)
      .on("postgres_changes", { event: "INSERT", schema: "public", table: "call_recordings" }, refetchActivity)
      .on("postgres_changes", { event: "*", schema: "public", table: "caller_work_sessions" }, () => {
        fetchActivity();
        fetchOverview();
      })
      .subscribe((status) => setLive(status === "SUBSCRIBED"));

    const poll = setInterval(() => {
      fetchOverview();
      fetchActivity();
      if (selectedRef.current) fetchDetails(selectedRef.current);
    }, POLL_MS);
    const tick = setInterval(() => setNow(Date.now()), 1_000);

    return () => {
      clearInterval(poll);
      clearInterval(tick);
      supabase.removeChannel(channel);
    };
  }, [supabase, fetchOverview, fetchDetails, fetchActivity]);

  // Default selection: first caller who is on a call / on duty
  useEffect(() => {
    if (!selectedId && members.length > 0) setSelectedId(members[0]!.caller_id);
  }, [members, selectedId]);

  useEffect(() => {
    if (!selectedId) return;
    setDetails((d) => (d?.profile.id === selectedId ? d : null));
    fetchDetails(selectedId);
  }, [selectedId, fetchDetails]);

  // ---- interactions -------------------------------------------------------

  const selectMember = useCallback(
    (callerId: string) => {
      setSelectedId(callerId);
      const m = members.find((x) => x.caller_id === callerId);
      if (m?.latitude != null && m.longitude != null) {
        setFocus({ lat: m.latitude, lng: m.longitude, key: Date.now() });
      }
    },
    [members]
  );

  const focusLocation = useCallback((lat: number, lng: number) => {
    setFocus({ lat, lng, key: Date.now() });
    mapSectionRef.current?.scrollIntoView({ behavior: "smooth", block: "center" });
  }, []);

  const refreshAll = () => {
    setOverviewLoading(true);
    fetchOverview();
    fetchActivity();
    if (selectedId) fetchDetails(selectedId);
  };

  // ---- derived ------------------------------------------------------------

  const totals = useMemo(() => teamTotals(members, now), [members, now]);
  const roster = useMemo(() => filterRoster(members, filter, query, now), [members, filter, query, now]);
  const attentionCount = useMemo(() => filterRoster(members, "alerts", "", now).length, [members, now]);
  const selectedMember = members.find((m) => m.caller_id === selectedId) ?? null;
  const trail = details && details.profile.id === selectedId ? details.locations_today : NO_TRAIL;
  const teamRate = connectRate(totals.connected, totals.calls);

  return (
    <div className="p-8 max-w-[1400px] mx-auto space-y-6">
      {/* Header */}
      <div className="flex flex-col sm:flex-row sm:items-center sm:justify-between gap-4">
        <div>
          <h1 className="text-2xl font-bold tracking-tight text-slate-900">Live Dashboard</h1>
          <p className="mt-1 text-sm text-slate-500">
            Where your team is, who is on duty or on a call, and each caller&apos;s full activity.
          </p>
        </div>
        <div className="flex items-center gap-3">
          <span
            className={`inline-flex items-center gap-1.5 px-3 py-1.5 rounded-full text-xs font-semibold border ${
              live ? "bg-emerald-50 text-emerald-700 border-emerald-200" : "bg-slate-50 text-slate-500 border-slate-200"
            }`}
            title={
              (live ? "Realtime connected" : "Realtime unavailable: refreshing every 15 seconds") +
              (lastUpdated ? ` · updated ${lastUpdated.toLocaleTimeString()}` : "")
            }
          >
            {live ? <Radio className="h-3.5 w-3.5 animate-pulse" /> : <Clock className="h-3.5 w-3.5" />}
            {live ? "Live" : "Auto-refresh · 15s"}
          </span>
          <button
            onClick={refreshAll}
            className="inline-flex items-center gap-2 px-4 py-2.5 rounded-xl font-medium text-sm text-slate-700 bg-white border border-slate-200 hover:bg-slate-50 transition shadow-sm"
          >
            <RefreshCw className={`h-4 w-4 ${overviewLoading ? "animate-spin" : ""}`} />
            Refresh
          </button>
        </div>
      </div>

      {overviewError && (
        <div className="flex items-start gap-2 p-3 rounded-xl bg-rose-50 border border-rose-200 text-sm text-rose-800">
          <AlertTriangle className="h-4 w-4 mt-0.5 shrink-0" />
          <span>
            Could not load the team: {overviewError}
            {/function .* does not exist|PGRST202/i.test(overviewError) &&
              " — apply the latest Supabase migrations (20261212000001 and 20261212000002)."}
          </span>
        </div>
      )}

      {/* KPI row */}
      <div className="grid grid-cols-2 md:grid-cols-3 xl:grid-cols-5 gap-4">
        <StatTile label="On duty now" value={totals.onDuty} hint={`of ${totals.active} active callers`} />
        <StatTile label="On a call now" value={totals.onCall} />
        <StatTile label="Calls today" value={compactNumber(totals.calls)} />
        <StatTile
          label="Connected today"
          value={compactNumber(totals.connected)}
          hint={teamRate != null ? `${teamRate}% of calls` : undefined}
        />
        <StatTile label="Talk time today" value={formatDuration(totals.talkSeconds)} />
      </div>

      {/* Map + roster */}
      <div ref={mapSectionRef} className="grid grid-cols-1 lg:grid-cols-3 gap-6">
        <div className="lg:col-span-2 bg-white rounded-2xl border border-slate-200/80 shadow-sm overflow-hidden">
          <LiveMap
            className="h-[480px]"
            members={members}
            selectedId={selectedId}
            trail={trail}
            focus={focus}
            onSelect={selectMember}
          />
        </div>

        <div className="bg-white rounded-2xl border border-slate-200/80 shadow-sm flex flex-col h-[480px]">
          <div className="p-4 border-b border-slate-100 space-y-3">
            <div className="relative">
              <Search className="h-4 w-4 text-slate-400 absolute left-3 top-1/2 -translate-y-1/2" />
              <input
                value={query}
                onChange={(e) => setQuery(e.target.value)}
                placeholder="Search name, email or phone"
                className="w-full pl-9 pr-3 py-2 rounded-xl border border-slate-200 text-sm focus:outline-none focus:ring-2 focus:ring-indigo-500/30 focus:border-indigo-400"
              />
            </div>
            <div className="flex gap-1 text-xs" role="tablist">
              {FILTERS.map((f) => (
                <button
                  key={f.key}
                  role="tab"
                  aria-selected={filter === f.key}
                  onClick={() => setFilter(f.key)}
                  className={`px-2.5 py-1.5 rounded-lg font-medium transition ${
                    filter === f.key ? "bg-slate-900 text-white" : "text-slate-600 hover:bg-slate-100"
                  }`}
                >
                  {f.label}
                  {f.key === "alerts" && attentionCount > 0 && (
                    <span className={`ml-1 ${filter === f.key ? "text-amber-300" : "text-amber-600"}`}>{attentionCount}</span>
                  )}
                </button>
              ))}
            </div>
          </div>

          <ul className="flex-1 overflow-y-auto divide-y divide-slate-100">
            {overviewLoading && members.length === 0 && (
              <li className="p-6 flex justify-center text-slate-400">
                <Loader2 className="h-5 w-5 animate-spin" />
              </li>
            )}
            {!overviewLoading && roster.length === 0 && (
              <li className="p-6 text-center text-sm text-slate-400">No callers match.</li>
            )}
            {roster.map((m) => {
              const fresh = locationFreshness(m.location_captured_at, now);
              const onDuty = m.status === "on_call" || m.status === "on_duty";
              const selected = m.caller_id === selectedId;
              return (
                <li key={m.caller_id}>
                  <button
                    onClick={() => selectMember(m.caller_id)}
                    className={`w-full text-left px-4 py-3 transition ${selected ? "bg-indigo-50/70" : "hover:bg-slate-50"}`}
                    aria-current={selected}
                  >
                    <div className="flex items-start gap-3">
                      <div className="relative shrink-0">
                        <div className="h-9 w-9 rounded-xl bg-slate-100 text-slate-700 text-xs font-bold flex items-center justify-center">
                          {initials(m.full_name)}
                        </div>
                        <span
                          className={`absolute -bottom-0.5 -right-0.5 h-3 w-3 rounded-full ring-2 ring-white ${STATUS_META[m.status].dot}`}
                        />
                      </div>
                      <div className="min-w-0 flex-1">
                        <div className="flex items-center justify-between gap-2">
                          <span className="font-semibold text-sm text-slate-900 truncate">{m.full_name}</span>
                          <StatusBadge status={m.status} />
                        </div>
                        <div className="mt-0.5 text-[11px] text-slate-500 truncate">
                          {m.status === "on_call" && m.current_lead_name ? (
                            <span className="text-indigo-700 font-medium">
                              Calling {m.current_lead_name} · {formatDuration(secondsSince(m.current_dialed_at, now))}
                            </span>
                          ) : onDuty ? (
                            <>On duty for {formatDuration(secondsSince(m.session_started_at, now))}</>
                          ) : m.last_call_at ? (
                            <>Last call {timeAgo(m.last_call_at, now)}</>
                          ) : (
                            <>No calls yet</>
                          )}
                        </div>
                        <div className="mt-1 flex flex-wrap items-center gap-x-3 gap-y-0.5 text-[11px] text-slate-500">
                          <span>
                            <strong className="text-slate-700">{m.calls_today}</strong> calls
                          </span>
                          <span>
                            <strong className="text-slate-700">{formatDuration(m.talk_seconds_today)}</strong> talk
                          </span>
                          {m.location_captured_at ? (
                            <span
                              className={`inline-flex items-center gap-0.5 ${
                                onDuty && fresh === "stale" ? "text-amber-700 font-medium" : ""
                              }`}
                            >
                              {onDuty && fresh === "stale" && <Clock className="h-3 w-3" />}
                              {m.location_kind ? KIND_LABEL[m.location_kind] : "Location"} {timeAgo(m.location_captured_at, now)}
                            </span>
                          ) : (
                            onDuty && (
                              <span className="inline-flex items-center gap-0.5 text-amber-700 font-medium">
                                <MapPinOff className="h-3 w-3" /> No location
                              </span>
                            )
                          )}
                          {m.is_mocked && (
                            <span className="inline-flex items-center gap-0.5 text-rose-700 font-semibold">
                              <AlertTriangle className="h-3 w-3" /> Fake GPS
                            </span>
                          )}
                          {m.open_flags > 0 && (
                            <span className="inline-flex items-center gap-0.5 text-amber-700 font-medium">
                              <AlertTriangle className="h-3 w-3" /> {m.open_flags} flag{m.open_flags > 1 ? "s" : ""}
                            </span>
                          )}
                        </div>
                      </div>
                    </div>
                  </button>
                </li>
              );
            })}
          </ul>
        </div>
      </div>

      {/* Real-time activity & deal alerts */}
      <ActivityFeed
        events={activity}
        filter={activityFilter}
        onFilterChange={setActivityFilter}
        now={now}
        loading={activityLoading}
      />

      {/* Selected caller */}
      <CallerDetailPanel
        details={details && details.profile.id === selectedId ? details : null}
        status={selectedMember?.status ?? null}
        loading={detailsLoading}
        error={detailsError}
        now={now}
        onFocusLocation={focusLocation}
      />

      <div className="flex items-start gap-2 p-3 rounded-xl bg-slate-100/70 border border-slate-200 text-[11px] text-slate-500">
        <ShieldCheck className="h-4 w-4 shrink-0 text-slate-400" />
        <p className="leading-relaxed">
          Location is shared only while a caller is on duty: their position streams live between clock-in and clock-out,
          with a notification shown on their phone the whole time. Nothing is collected while a caller is off duty.
          Callers agree to this on first sign-in.
        </p>
      </div>
    </div>
  );
}

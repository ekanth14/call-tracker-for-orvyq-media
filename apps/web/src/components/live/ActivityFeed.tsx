"use client";

import React from "react";
import { Handshake, LogIn, LogOut, Mic, PhoneCall } from "lucide-react";
import {
  ACTIVITY_FILTERS,
  ActivityEvent,
  ActivityFilter,
  ActivityType,
  OUTCOME_META,
  countDeals,
  filterActivity,
  formatDuration,
} from "@/lib/live-dashboard";
import { timeAgo } from "@/lib/location";
import { RecordingPlayer } from "@/components/recordings/RecordingPlayer";

const TYPE_META: Record<
  ActivityType,
  { icon: React.ComponentType<{ className?: string }>; chip: string; verb: string }
> = {
  deal: { icon: Handshake, chip: "bg-emerald-100 text-emerald-700", verb: "marked a deal with" },
  call: { icon: PhoneCall, chip: "bg-indigo-50 text-indigo-600", verb: "logged a call with" },
  recording: { icon: Mic, chip: "bg-violet-50 text-violet-600", verb: "has a recording with" },
  clock_in: { icon: LogIn, chip: "bg-slate-100 text-slate-600", verb: "clocked in" },
  clock_out: { icon: LogOut, chip: "bg-slate-100 text-slate-500", verb: "clocked out" },
};

function leadLabel(e: ActivityEvent): string {
  return e.lead_name || e.lead_company || e.lead_phone || "a lead";
}

function ActivityRow({ e, now }: { e: ActivityEvent; now: number }) {
  const meta = TYPE_META[e.type];
  const Icon = meta.icon;
  const isDeal = e.type === "deal";
  const hasLead = e.type !== "clock_in" && e.type !== "clock_out";

  return (
    <li
      className={`flex gap-3 p-3 ${
        isDeal ? "bg-emerald-50/60 border-l-2 border-emerald-400" : "border-l-2 border-transparent"
      }`}
    >
      <span className={`mt-0.5 flex h-8 w-8 shrink-0 items-center justify-center rounded-full ${meta.chip}`}>
        <Icon className="h-4 w-4" />
      </span>
      <div className="min-w-0 flex-1">
        <p className="text-sm text-slate-700">
          <span className="font-semibold text-slate-900">{e.caller_name}</span>{" "}
          <span className="text-slate-500">{meta.verb}</span>
          {hasLead && <span className="font-medium text-slate-800"> {leadLabel(e)}</span>}
          {isDeal && (
            <span className="ml-1.5 inline-flex items-center rounded-full bg-emerald-600 px-1.5 py-0.5 text-[10px] font-bold uppercase tracking-wide text-white">
              Deal
            </span>
          )}
        </p>
        <div className="mt-0.5 flex flex-wrap items-center gap-x-2 gap-y-0.5 text-[11px] text-slate-400">
          <span title={new Date(e.at).toLocaleString()}>{timeAgo(e.at, now)}</span>
          {e.type === "call" && e.outcome && (
            <span className={`rounded-full border px-1.5 py-px font-medium ${OUTCOME_META[e.outcome].badge}`}>
              {OUTCOME_META[e.outcome].label}
            </span>
          )}
          {(e.type === "call" || e.type === "deal") && e.talk_secs != null && e.talk_secs > 0 && (
            <span>{formatDuration(e.talk_secs)} talk</span>
          )}
          {e.type === "clock_out" && e.talk_secs != null && e.talk_secs > 0 && (
            <span>shift {formatDuration(e.talk_secs)}</span>
          )}
        </div>
        {e.note && isDeal && (
          <p className="mt-1 rounded-md bg-white/70 px-2 py-1 text-xs italic text-slate-600">“{e.note}”</p>
        )}
        {e.recording && (
          <div className="mt-1.5">
            <RecordingPlayer recording={e.recording} compact />
          </div>
        )}
      </div>
    </li>
  );
}

export default function ActivityFeed({
  events,
  filter,
  onFilterChange,
  now,
  loading,
}: {
  events: ActivityEvent[];
  filter: ActivityFilter;
  onFilterChange: (f: ActivityFilter) => void;
  now: number;
  loading?: boolean;
}) {
  const shown = filterActivity(events, filter);
  const deals = countDeals(events);

  return (
    <div className="flex h-[520px] flex-col rounded-2xl border border-slate-200/80 bg-white shadow-sm">
      <div className="border-b border-slate-100 p-4">
        <div className="flex items-center justify-between gap-2">
          <h2 className="text-sm font-semibold text-slate-900">Team activity</h2>
          <div className="flex items-center gap-2">
            {deals > 0 && (
              <span className="inline-flex items-center gap-1 rounded-full bg-emerald-600 px-2 py-0.5 text-[11px] font-semibold text-white">
                <Handshake className="h-3 w-3" />
                {deals} {deals === 1 ? "deal" : "deals"}
              </span>
            )}
            <span className="text-[11px] text-slate-400">Last 24 hours</span>
          </div>
        </div>
        <div className="mt-3 flex flex-wrap gap-1.5">
          {ACTIVITY_FILTERS.map((f) => {
            const active = filter === f.id;
            return (
              <button
                key={f.id}
                type="button"
                onClick={() => onFilterChange(f.id)}
                className={`rounded-full px-2.5 py-1 text-xs font-medium transition ${
                  active
                    ? "bg-slate-900 text-white"
                    : "bg-slate-100 text-slate-600 hover:bg-slate-200"
                }`}
              >
                {f.label}
              </button>
            );
          })}
        </div>
      </div>

      {shown.length === 0 ? (
        <div className="flex flex-1 items-center justify-center p-6 text-center text-sm text-slate-400">
          {loading ? "Loading activity…" : "No activity in this view yet."}
        </div>
      ) : (
        <ul className="flex-1 divide-y divide-slate-100 overflow-y-auto">
          {shown.map((e) => (
            <ActivityRow key={e.event_id} e={e} now={now} />
          ))}
        </ul>
      )}
    </div>
  );
}

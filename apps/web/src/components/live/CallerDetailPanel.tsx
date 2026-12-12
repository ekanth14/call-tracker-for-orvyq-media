"use client";

import React, { useEffect, useState } from "react";
import Link from "next/link";
import {
  AlertTriangle,
  Ban,
  CalendarClock,
  CheckCircle2,
  Clock,
  ExternalLink,
  Flag,
  ListChecks,
  Loader2,
  Mail,
  MapPin,
  Moon,
  Phone,
  PhoneCall,
  ShieldCheck,
  Smartphone,
  UserCircle2,
} from "lucide-react";
import { KIND_LABEL, googleMapsUrl, timeAgo } from "@/lib/location";
import { createClient } from "@/lib/supabase/client";
import { RecordingPlayer } from "@/components/recordings/RecordingPlayer";
import { CallRecordingSummary, RECORDING_COLUMNS, fetchRecordingsForCalls } from "@/lib/recordings";
import {
  CallerDetails,
  LEAD_STATUS_LABEL,
  MemberStatus,
  OUTCOME_META,
  STATUS_META,
  connectRate,
  formatDuration,
  initials,
  locationFreshness,
  secondsSince,
} from "@/lib/live-dashboard";

interface Props {
  details: CallerDetails | null;
  status: MemberStatus | null;
  loading: boolean;
  error: string | null;
  now: number;
  onFocusLocation: (lat: number, lng: number) => void;
}

const timeFmt: Intl.DateTimeFormatOptions = { hour: "2-digit", minute: "2-digit" };

function fmtTime(iso: string | null | undefined) {
  return iso ? new Date(iso).toLocaleTimeString([], timeFmt) : "—";
}

function fmtDateTime(iso: string | null | undefined) {
  return iso
    ? new Date(iso).toLocaleString([], { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" })
    : "—";
}

export function StatusBadge({ status }: { status: MemberStatus }) {
  const meta = STATUS_META[status];
  const Icon = status === "on_call" ? PhoneCall : status === "on_duty" ? CheckCircle2 : status === "off_duty" ? Moon : Ban;
  return (
    <span className={`inline-flex items-center gap-1 px-2 py-0.5 rounded-full text-[11px] font-semibold border ${meta.badge}`}>
      <Icon className="h-3 w-3" />
      {meta.label}
    </span>
  );
}

function Card({
  title,
  icon: Icon,
  children,
  action,
  className = "",
}: {
  title: string;
  icon: React.ComponentType<{ className?: string }>;
  children: React.ReactNode;
  action?: React.ReactNode;
  className?: string;
}) {
  return (
    <section className={`bg-white rounded-2xl border border-slate-200/80 shadow-sm ${className}`}>
      <header className="flex items-center justify-between gap-2 px-5 pt-4 pb-2">
        <h3 className="flex items-center gap-2 text-sm font-semibold text-slate-900">
          <Icon className="h-4 w-4 text-slate-400" />
          {title}
        </h3>
        {action}
      </header>
      <div className="px-5 pb-4">{children}</div>
    </section>
  );
}

function Stat({ label, value, hint }: { label: string; value: React.ReactNode; hint?: React.ReactNode }) {
  return (
    <div className="rounded-xl bg-slate-50 border border-slate-100 px-3 py-2.5">
      <div className="text-[11px] font-medium text-slate-500">{label}</div>
      <div className="mt-0.5 text-lg font-semibold text-slate-900">{value}</div>
      {hint && <div className="text-[11px] text-slate-400">{hint}</div>}
    </div>
  );
}

function QuotaMeter({ worked, target }: { worked: number; target: number }) {
  const pct = Math.min(100, Math.round((worked / Math.max(1, target)) * 100));
  const met = worked >= target;
  return (
    <div>
      <div className="flex items-baseline justify-between text-xs">
        <span className="text-slate-500">Worked today</span>
        <span className="font-semibold text-slate-900">
          {formatDuration(worked)} <span className="font-normal text-slate-400">of {formatDuration(target)}</span>
        </span>
      </div>
      <div
        className={`mt-1.5 h-2 rounded-full ${met ? "bg-emerald-100" : "bg-indigo-100"}`}
        role="progressbar"
        aria-label="Daily work quota"
        aria-valuemin={0}
        aria-valuemax={100}
        aria-valuenow={pct}
      >
        <div
          className={`h-2 rounded-full ${met ? "bg-emerald-500" : "bg-indigo-500"}`}
          style={{ width: `${pct}%` }}
        />
      </div>
      <div className="mt-1 text-[11px] text-slate-500 flex items-center gap-1">
        {met ? (
          <>
            <CheckCircle2 className="h-3 w-3 text-emerald-600" /> Daily quota met
          </>
        ) : (
          <>{pct}% of the 2-hour daily quota</>
        )}
      </div>
    </div>
  );
}

/**
 * Recordings for the calls shown in the panel. Refetched when the list of calls
 * changes and once a minute, because recordings arrive shortly after a call.
 */
function useCallRecordings(callIds: string[], minuteTick: number) {
  const key = callIds.join(",");
  const [byCall, setByCall] = useState<Record<string, CallRecordingSummary>>({});
  useEffect(() => {
    if (!key) {
      setByCall({});
      return;
    }
    let cancelled = false;
    const supabase = createClient();
    fetchRecordingsForCalls(
      (ids) => supabase.from("call_recordings").select(RECORDING_COLUMNS).in("call_id", ids),
      key.split(",")
    ).then((map) => {
      if (!cancelled) setByCall(map);
    });
    return () => {
      cancelled = true;
    };
  }, [key, minuteTick]);
  return byCall;
}

export default function CallerDetailPanel({ details, status, loading, error, now, onFocusLocation }: Props) {
  const recordings = useCallRecordings(
    details?.recent_calls.map((c) => c.id) ?? [],
    Math.floor(now / 60000)
  );

  if (error) {
    return (
      <div className="flex items-start gap-2 p-4 rounded-2xl bg-rose-50 border border-rose-200 text-sm text-rose-800">
        <AlertTriangle className="h-4 w-4 mt-0.5 shrink-0" />
        Could not load caller details: {error}
      </div>
    );
  }

  if (!details) {
    return (
      <div className="p-10 rounded-2xl border border-dashed border-slate-300 bg-white text-center text-sm text-slate-500">
        {loading ? (
          <Loader2 className="h-5 w-5 animate-spin mx-auto text-slate-400" />
        ) : (
          <>
            <UserCircle2 className="h-8 w-8 mx-auto mb-2 text-slate-300" />
            Select a caller on the map or in the list to see their full details.
          </>
        )}
      </div>
    );
  }

  const { profile, duty, current_call, today, last_location } = details;
  const rate = connectRate(today.connected, today.calls);
  const freshness = locationFreshness(last_location?.captured_at, now);
  const leadStatuses = Object.entries(details.leads.by_status).sort((a, b) => b[1] - a[1]);

  return (
    <div className="space-y-4" aria-busy={loading}>
      {/* Identity & contact */}
      <section className="bg-white rounded-2xl border border-slate-200/80 shadow-sm p-5 flex flex-col md:flex-row md:items-center gap-4">
        <div className="flex items-center gap-4 min-w-0 flex-1">
          <div className="h-14 w-14 shrink-0 rounded-2xl bg-indigo-600 text-white flex items-center justify-center text-lg font-bold">
            {initials(profile.full_name)}
          </div>
          <div className="min-w-0">
            <div className="flex flex-wrap items-center gap-2">
              <h2 className="text-lg font-bold text-slate-900 truncate">{profile.full_name}</h2>
              {status && <StatusBadge status={status} />}
              <span className="text-[11px] uppercase tracking-wide font-semibold text-slate-400">{profile.role}</span>
              {loading && <Loader2 className="h-3.5 w-3.5 animate-spin text-slate-400" />}
            </div>
            <div className="mt-1 flex flex-wrap gap-x-4 gap-y-1 text-sm text-slate-600">
              {profile.mobile_e164 && (
                <a href={`tel:${profile.mobile_e164}`} className="inline-flex items-center gap-1.5 hover:text-indigo-600">
                  <Phone className="h-3.5 w-3.5 text-slate-400" />
                  {profile.mobile_e164}
                  {profile.mobile_verified_at && <ShieldCheck className="h-3.5 w-3.5 text-emerald-600" aria-label="Verified" />}
                </a>
              )}
              {profile.email && (
                <a href={`mailto:${profile.email}`} className="inline-flex items-center gap-1.5 hover:text-indigo-600">
                  <Mail className="h-3.5 w-3.5 text-slate-400" />
                  {profile.email}
                </a>
              )}
              <span className="inline-flex items-center gap-1.5 text-slate-400">
                <CalendarClock className="h-3.5 w-3.5" />
                Joined {new Date(profile.created_at).toLocaleDateString([], { day: "numeric", month: "short", year: "numeric" })}
              </span>
            </div>
          </div>
        </div>
        <div className="flex flex-wrap gap-2">
          {last_location && (
            <a
              href={googleMapsUrl(last_location.latitude, last_location.longitude)}
              target="_blank"
              rel="noopener noreferrer"
              className="inline-flex items-center gap-1.5 px-3 py-2 rounded-xl text-sm font-medium bg-white border border-slate-200 text-slate-700 hover:bg-slate-50"
            >
              <MapPin className="h-4 w-4" /> Google Maps
            </a>
          )}
          <Link
            href="/calls"
            className="inline-flex items-center gap-1.5 px-3 py-2 rounded-xl text-sm font-medium bg-white border border-slate-200 text-slate-700 hover:bg-slate-50"
          >
            <ListChecks className="h-4 w-4" /> Call log
          </Link>
        </div>
      </section>

      {/* Shift · current call · location */}
      <div className="grid grid-cols-1 lg:grid-cols-3 gap-4">
        <Card title="Shift" icon={Clock}>
          <div className="text-sm text-slate-700 mb-3">
            {duty.is_on_duty ? (
              <>
                Clocked in at <strong>{fmtTime(duty.session_started_at)}</strong>
                <span className="text-slate-400"> · {formatDuration(secondsSince(duty.session_started_at, now))} ago</span>
              </>
            ) : (
              <span className="text-slate-500">Not clocked in</span>
            )}
          </div>
          <QuotaMeter worked={duty.active_seconds_today} target={duty.quota_target_seconds} />
          {duty.sessions_today.length > 0 && (
            <ul className="mt-3 space-y-1 text-xs text-slate-600">
              {duty.sessions_today.map((s, i) => (
                <li key={i} className="flex justify-between tabular-nums">
                  <span>
                    {fmtTime(s.started_at)} – {s.is_active ? <span className="text-emerald-700 font-medium">now</span> : fmtTime(s.ended_at)}
                  </span>
                  <span className="text-slate-400">{formatDuration(s.duration_seconds)}</span>
                </li>
              ))}
            </ul>
          )}
        </Card>

        <Card title="Current call" icon={PhoneCall}>
          {current_call ? (
            <div className="space-y-1.5">
              <div className="text-base font-semibold text-slate-900">
                {current_call.lead_name ?? current_call.lead_company ?? "Unnamed lead"}
              </div>
              {current_call.lead_company && current_call.lead_name && (
                <div className="text-sm text-slate-500">{current_call.lead_company}</div>
              )}
              {current_call.lead_phone && <div className="text-sm text-slate-600 tabular-nums">{current_call.lead_phone}</div>}
              <div className="inline-flex items-center gap-1.5 mt-1 text-xs font-medium text-indigo-700">
                <span className="h-2 w-2 rounded-full bg-indigo-600 animate-pulse" />
                Dialled {formatDuration(secondsSince(current_call.dialed_at, now))} ago
              </div>
              <p className="text-[11px] text-slate-400">The call stays open until the caller submits the post-call form.</p>
            </div>
          ) : (
            <div className="text-sm text-slate-500">Not on a call right now.</div>
          )}
        </Card>

        <Card
          title="Last location"
          icon={MapPin}
          action={
            last_location && (
              <button
                onClick={() => onFocusLocation(last_location.latitude, last_location.longitude)}
                className="text-xs font-medium text-indigo-600 hover:text-indigo-700"
              >
                Show on map
              </button>
            )
          }
        >
          {last_location ? (
            <div className="space-y-1.5 text-sm">
              <div className="text-slate-900">
                <strong>{KIND_LABEL[last_location.kind]}</strong>{" "}
                <span className="text-slate-500">· {timeAgo(last_location.captured_at, now)}</span>
              </div>
              <div className="text-xs text-slate-500 tabular-nums">
                {last_location.latitude.toFixed(5)}, {last_location.longitude.toFixed(5)}
                {last_location.accuracy_m != null && <> · ±{Math.round(last_location.accuracy_m)} m</>}
              </div>
              {last_location.is_mocked && (
                <div className="flex items-center gap-1.5 text-xs font-semibold text-rose-700">
                  <AlertTriangle className="h-3.5 w-3.5" /> Phone reported a fake GPS location
                </div>
              )}
              {duty.is_on_duty && freshness === "stale" && (
                <div className="flex items-center gap-1.5 text-xs font-medium text-amber-700">
                  <Clock className="h-3.5 w-3.5" /> Over 2 hours old: no call submitted since
                </div>
              )}
              <p className="text-[11px] text-slate-400">
                Recorded at clock-in and when each call is submitted, not continuously.
              </p>
            </div>
          ) : (
            <div className="text-sm text-slate-500">
              No location yet. It is recorded when the caller clocks in or submits a call, if they allow location access.
            </div>
          )}
        </Card>
      </div>

      {/* Today's numbers */}
      <Card title="Today" icon={ListChecks}>
        <div className="grid grid-cols-2 sm:grid-cols-3 lg:grid-cols-6 gap-3">
          <Stat label="Calls" value={today.calls} />
          <Stat label="Connected" value={today.connected} hint={rate != null ? `${rate}% of calls` : undefined} />
          <Stat label="Interested" value={today.interested} />
          <Stat label="Not interested" value={today.not_interested} />
          <Stat label="Talk time" value={formatDuration(today.talk_seconds)} />
          <Stat
            label="Verified by call log"
            value={`${today.device_verified} / ${today.calls}`}
            hint={today.manual > 0 ? `${today.manual} entered manually` : undefined}
          />
        </div>
      </Card>

      <div className="grid grid-cols-1 xl:grid-cols-3 gap-4 items-start">
        {/* Recent calls */}
        <Card title="Recent calls" icon={Phone} className="xl:col-span-2">
          {details.recent_calls.length === 0 ? (
            <div className="text-sm text-slate-500">No calls recorded yet.</div>
          ) : (
            <div className="overflow-x-auto -mx-5">
              <table className="w-full text-sm">
                <thead>
                  <tr className="text-left text-[11px] font-semibold uppercase tracking-wide text-slate-400 border-b border-slate-100">
                    <th className="px-5 py-2">When</th>
                    <th className="px-2 py-2">Lead</th>
                    <th className="px-2 py-2">Outcome</th>
                    <th className="px-2 py-2 text-right">Talk</th>
                    <th className="px-2 py-2">Recording</th>
                    <th className="px-2 py-2">Proof</th>
                    <th className="px-5 py-2">Location</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-slate-100">
                  {details.recent_calls.map((c) => (
                    <tr key={c.id} className="align-top">
                      <td className="px-5 py-2.5 whitespace-nowrap text-slate-600 tabular-nums">{fmtDateTime(c.initiated_at)}</td>
                      <td className="px-2 py-2.5">
                        <div className="font-medium text-slate-900">{c.lead_name ?? c.lead_company ?? "Unnamed lead"}</div>
                        <div className="text-[11px] text-slate-500">
                          {[c.lead_name ? c.lead_company : null, c.lead_phone].filter(Boolean).join(" · ")}
                        </div>
                        {(c.note || (c.reasons && c.reasons.length > 0)) && (
                          <div className="mt-1 text-[11px] text-slate-500 max-w-xs">
                            {c.reasons?.join(", ")}
                            {c.reasons?.length && c.note ? " — " : ""}
                            {c.note && <span className="italic">“{c.note}”</span>}
                          </div>
                        )}
                      </td>
                      <td className="px-2 py-2.5">
                        {c.outcome ? (
                          <span className={`inline-block px-2 py-0.5 rounded-full text-[11px] font-semibold border ${OUTCOME_META[c.outcome].badge}`}>
                            {OUTCOME_META[c.outcome].label}
                          </span>
                        ) : (
                          <span className="text-slate-400 text-xs">—</span>
                        )}
                      </td>
                      <td className="px-2 py-2.5 text-right tabular-nums text-slate-700">{formatDuration(c.talk_secs)}</td>
                      <td className="px-2 py-2.5">
                        {recordings[c.id] ? (
                          <RecordingPlayer recording={recordings[c.id]} compact />
                        ) : (
                          <span className="text-slate-400 text-xs">—</span>
                        )}
                      </td>
                      <td className="px-2 py-2.5 whitespace-nowrap text-xs">
                        {c.source === "device_log" ? (
                          <span className="inline-flex items-center gap-1 text-emerald-700">
                            <ShieldCheck className="h-3.5 w-3.5" /> Call log
                          </span>
                        ) : (
                          <span className="inline-flex items-center gap-1 text-amber-700">
                            <AlertTriangle className="h-3.5 w-3.5" /> Manual
                          </span>
                        )}
                      </td>
                      <td className="px-5 py-2.5 whitespace-nowrap text-xs">
                        {c.latitude != null && c.longitude != null ? (
                          <div className="flex items-center gap-2">
                            <button
                              onClick={() => onFocusLocation(c.latitude!, c.longitude!)}
                              className="inline-flex items-center gap-1 font-medium text-indigo-600 hover:text-indigo-700"
                            >
                              <MapPin className="h-3.5 w-3.5" /> Map
                            </button>
                            <a
                              href={googleMapsUrl(c.latitude, c.longitude)}
                              target="_blank"
                              rel="noopener noreferrer"
                              className="text-slate-400 hover:text-slate-600"
                              aria-label="Open in Google Maps"
                            >
                              <ExternalLink className="h-3.5 w-3.5" />
                            </a>
                            {c.is_mocked && (
                              <span className="inline-flex items-center gap-0.5 font-semibold text-rose-700">
                                <AlertTriangle className="h-3 w-3" /> Fake GPS
                              </span>
                            )}
                          </div>
                        ) : (
                          <span className="text-slate-400">Not recorded</span>
                        )}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </Card>

        {/* Right column */}
        <div className="space-y-4">
          <Card title="Location check-ins today" icon={MapPin}>
            {details.locations_today.length === 0 ? (
              <div className="text-sm text-slate-500">None today.</div>
            ) : (
              <ol className="space-y-1.5 text-xs">
                {details.locations_today.map((p, i) => (
                  <li key={p.id ?? i} className="flex items-center justify-between gap-2">
                    <button
                      onClick={() => onFocusLocation(p.latitude, p.longitude)}
                      className="flex items-center gap-2 text-left text-slate-700 hover:text-indigo-600"
                    >
                      <span className="h-5 w-5 shrink-0 rounded-full bg-indigo-50 text-indigo-700 text-[10px] font-bold flex items-center justify-center">
                        {i + 1}
                      </span>
                      {KIND_LABEL[p.kind]}
                      {p.is_mocked && <AlertTriangle className="h-3 w-3 text-rose-600" aria-label="Fake GPS reported" />}
                    </button>
                    <span className="text-slate-400 tabular-nums">{fmtTime(p.captured_at)}</span>
                  </li>
                ))}
              </ol>
            )}
          </Card>

          <Card title="Follow-ups" icon={CalendarClock}>
            <div className="flex gap-4 text-sm mb-2">
              <span>
                <strong className="text-slate-900">{details.follow_ups.open}</strong> <span className="text-slate-500">open</span>
              </span>
              {details.follow_ups.overdue > 0 && (
                <span className="inline-flex items-center gap-1 text-rose-700 font-medium">
                  <AlertTriangle className="h-3.5 w-3.5" /> {details.follow_ups.overdue} overdue
                </span>
              )}
            </div>
            {details.follow_ups.upcoming.length > 0 && (
              <ul className="space-y-1 text-xs">
                {details.follow_ups.upcoming.map((f) => (
                  <li key={f.id} className="flex justify-between gap-2">
                    <span className="text-slate-700 truncate">
                      {f.lead_name ?? f.lead_company ?? "Lead"} <span className="text-slate-400">· {f.type}</span>
                    </span>
                    <span className={`tabular-nums shrink-0 ${new Date(f.due_at).getTime() < now ? "text-rose-700 font-medium" : "text-slate-400"}`}>
                      {fmtDateTime(f.due_at)}
                    </span>
                  </li>
                ))}
              </ul>
            )}
          </Card>

          <Card title="Assigned leads" icon={ListChecks}>
            <div className="text-sm mb-2">
              <strong className="text-slate-900">{details.leads.assigned_total}</strong>{" "}
              <span className="text-slate-500">assigned</span>
            </div>
            {leadStatuses.length > 0 && (
              <ul className="space-y-1 text-xs">
                {leadStatuses.map(([s, n]) => (
                  <li key={s} className="flex justify-between">
                    <span className="text-slate-600">{LEAD_STATUS_LABEL[s] ?? s}</span>
                    <span className="tabular-nums text-slate-900 font-medium">{n}</span>
                  </li>
                ))}
              </ul>
            )}
          </Card>
        </div>
      </div>

      <div className="grid grid-cols-1 lg:grid-cols-3 gap-4">
        <Card title="Last 7 days" icon={CalendarClock}>
          <table className="w-full text-xs">
            <thead>
              <tr className="text-left text-[10px] font-semibold uppercase tracking-wide text-slate-400">
                <th className="py-1">Day</th>
                <th className="py-1 text-right">Worked</th>
                <th className="py-1 text-right">Calls</th>
                <th className="py-1 text-right">Conn.</th>
                <th className="py-1 text-right">Talk</th>
              </tr>
            </thead>
            <tbody className="tabular-nums">
              {details.last_7_days.map((d) => (
                <tr key={d.date} className="border-t border-slate-100">
                  <td className="py-1 text-slate-600">
                    {d.date === details.workday
                      ? "Today"
                      : new Date(`${d.date}T00:00:00`).toLocaleDateString([], { weekday: "short", day: "numeric" })}
                  </td>
                  <td className="py-1 text-right text-slate-700">{d.work_seconds ? formatDuration(d.work_seconds) : "—"}</td>
                  <td className="py-1 text-right text-slate-900 font-medium">{d.calls}</td>
                  <td className="py-1 text-right text-slate-700">{d.connected}</td>
                  <td className="py-1 text-right text-slate-700">{d.talk_seconds ? formatDuration(d.talk_seconds) : "—"}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </Card>

        <Card
          title="Audit flags"
          icon={Flag}
          action={
            <Link href="/flags" className="text-xs font-medium text-indigo-600 hover:text-indigo-700">
              Review
            </Link>
          }
        >
          <div className="text-sm mb-2">
            <strong className="text-slate-900">{details.flags.open}</strong> <span className="text-slate-500">open</span>
          </div>
          {details.flags.recent.length === 0 ? (
            <div className="text-xs text-slate-400">No flags raised.</div>
          ) : (
            <ul className="space-y-1 text-xs">
              {details.flags.recent.map((f) => (
                <li key={f.id} className="flex justify-between gap-2">
                  <span className="text-slate-700 truncate">
                    {f.rule_code.replace(/_/g, " ").toLowerCase()}{" "}
                    <span className={f.severity === "high" ? "text-rose-700 font-medium" : "text-slate-400"}>· {f.severity}</span>
                  </span>
                  <span className="text-slate-400 shrink-0">{f.status}</span>
                </li>
              ))}
            </ul>
          )}
        </Card>

        <Card title="Devices" icon={Smartphone}>
          {details.devices.length === 0 ? (
            <div className="text-xs text-slate-400">No registered devices (iOS web app users have none).</div>
          ) : (
            <ul className="space-y-2 text-xs">
              {details.devices.map((d) => (
                <li key={d.id} className="flex justify-between gap-2">
                  <div>
                    <div className="font-medium text-slate-800">{d.device_label ?? "Android device"}</div>
                    <div className="text-slate-400">
                      App {d.app_version ?? "?"} · synced {d.last_sync_at ? timeAgo(d.last_sync_at, now) : "never"}
                    </div>
                  </div>
                  {d.permissions_ok ? (
                    <span className="inline-flex items-center gap-1 text-emerald-700 shrink-0">
                      <CheckCircle2 className="h-3.5 w-3.5" /> Permissions OK
                    </span>
                  ) : (
                    <span className="inline-flex items-center gap-1 text-amber-700 shrink-0">
                      <AlertTriangle className="h-3.5 w-3.5" /> Permissions missing
                    </span>
                  )}
                </li>
              ))}
            </ul>
          )}
        </Card>
      </div>
    </div>
  );
}

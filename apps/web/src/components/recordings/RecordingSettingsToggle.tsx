"use client";

import React, { useEffect, useState } from "react";
import { Loader2, Mic, MicOff } from "lucide-react";
import { createClient } from "@/lib/supabase/client";
import { DEFAULT_RECORDING_SETTINGS, RecordingSettings, parseRecordingSettings } from "@/lib/recordings";

/** Owner switch: whether caller phones upload their dialer's call recordings. */
export function RecordingSettingsToggle() {
  const [settings, setSettings] = useState<RecordingSettings | null>(null);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    const supabase = createClient();
    supabase
      .from("settings")
      .select("value")
      .eq("key", "call_recording")
      .maybeSingle()
      .then(({ data, error: err }) => {
        if (err) setError(err.message);
        setSettings(data ? parseRecordingSettings(data.value) : DEFAULT_RECORDING_SETTINGS);
      });
  }, []);

  const toggle = async () => {
    if (!settings) return;
    const next = !settings.enabled;
    if (
      !next &&
      !window.confirm("Turn call recording off? Phones stop uploading new recordings; existing ones are kept.")
    ) {
      return;
    }
    setSaving(true);
    setError(null);
    const { data, error: err } = await createClient().rpc("set_call_recording_settings", {
      p_enabled: next,
    });
    setSaving(false);
    if (err) {
      setError(err.message);
      return;
    }
    setSettings(parseRecordingSettings(data));
  };

  if (!settings) {
    return (
      <div className="inline-flex items-center gap-2 px-3 py-2 text-xs text-slate-500">
        <Loader2 className="h-3.5 w-3.5 animate-spin" /> Recording settings…
      </div>
    );
  }

  const on = settings.enabled;
  return (
    <div className="flex flex-col items-end gap-1">
      <button
        type="button"
        role="switch"
        aria-checked={on}
        aria-label="Call recording"
        onClick={toggle}
        disabled={saving}
        title={`Recordings are kept for ${settings.retention_days} days`}
        className={`inline-flex items-center gap-2 whitespace-nowrap rounded-xl border px-3 py-2.5 text-sm font-medium shadow-sm transition disabled:opacity-60 ${
          on
            ? "border-emerald-200 bg-emerald-50 text-emerald-800 hover:bg-emerald-100"
            : "border-slate-200 bg-white text-slate-600 hover:bg-slate-50"
        }`}
      >
        {saving ? (
          <Loader2 className="h-4 w-4 animate-spin" />
        ) : on ? (
          <Mic className="h-4 w-4" />
        ) : (
          <MicOff className="h-4 w-4" />
        )}
        Recording: {on ? "On" : "Off"}
        <span
          aria-hidden
          className={`relative ml-1 inline-block h-4 w-7 rounded-full transition ${on ? "bg-emerald-500" : "bg-slate-300"}`}
        >
          <span
            className={`absolute top-0.5 h-3 w-3 rounded-full bg-white shadow transition-all ${on ? "left-3.5" : "left-0.5"}`}
          />
        </span>
      </button>
      {error && <span className="text-[11px] text-rose-700">{error}</span>}
    </div>
  );
}

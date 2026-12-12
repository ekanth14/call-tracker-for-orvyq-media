"use client";

import React, { useEffect, useState } from "react";
import { AlertTriangle, Download, Loader2, Play, RotateCcw } from "lucide-react";
import {
  CallRecordingSummary,
  MATCH_METHOD_LABEL,
  canPlayInBrowser,
  formatBytes,
  formatRecordingLength,
  recordingFormatLabel,
} from "@/lib/recordings";

type State =
  | { kind: "idle" }
  | { kind: "loading" }
  | { kind: "ready"; url: string }
  | { kind: "error"; message: string };

async function fetchSignedUrl(recordingId: string, download: boolean): Promise<string> {
  const res = await fetch(`/api/recordings/${recordingId}${download ? "?download=1" : ""}`, {
    cache: "no-store",
  });
  const body = (await res.json().catch(() => ({}))) as { url?: string; error?: string };
  if (!res.ok || !body.url) throw new Error(body.error || `Request failed (${res.status})`);
  return body.url;
}

/**
 * Plays one call recording. The audio link is fetched only when the owner
 * presses Play (each fetch is logged), and expires after 10 minutes.
 */
export function RecordingPlayer({
  recording,
  compact = false,
}: {
  recording: CallRecordingSummary;
  compact?: boolean;
}) {
  const [state, setState] = useState<State>({ kind: "idle" });
  // Decided after mount: canPlayType only exists in the browser.
  const [playable, setPlayable] = useState(true);

  useEffect(() => {
    const probe = document.createElement("audio");
    setPlayable(canPlayInBrowser(recording.mime_type, (m) => probe.canPlayType(m)));
  }, [recording.mime_type]);

  const length = formatRecordingLength(recording.duration_seconds);
  const format = recordingFormatLabel(recording.mime_type);
  const details = `${format} · ${formatBytes(recording.size_bytes)} · ${MATCH_METHOD_LABEL[recording.match_method]}`;

  const play = async () => {
    setState({ kind: "loading" });
    try {
      setState({ kind: "ready", url: await fetchSignedUrl(recording.id, false) });
    } catch (e) {
      setState({ kind: "error", message: e instanceof Error ? e.message : "Could not load recording" });
    }
  };

  const download = async () => {
    try {
      window.location.assign(await fetchSignedUrl(recording.id, true));
    } catch (e) {
      setState({ kind: "error", message: e instanceof Error ? e.message : "Could not download recording" });
    }
  };

  if (state.kind === "ready") {
    return (
      <div className="flex flex-col gap-1">
        <audio
          controls
          autoPlay
          preload="auto"
          src={state.url}
          className={compact ? "h-8 w-52" : "h-9 w-64"}
          onError={() =>
            setState({ kind: "error", message: "Playback failed. The link may have expired." })
          }
        >
          Your browser cannot play this recording.
        </audio>
        <div className="flex items-center gap-2 text-[11px] text-slate-500">
          <span title={details}>{format}</span>
          <button
            type="button"
            onClick={download}
            className="inline-flex items-center gap-1 font-medium text-slate-600 hover:text-slate-900"
          >
            <Download className="h-3 w-3" /> Download
          </button>
        </div>
      </div>
    );
  }

  return (
    <div className="flex flex-col gap-1">
      <div className="flex items-center gap-2">
        {playable ? (
          <button
            type="button"
            onClick={play}
            disabled={state.kind === "loading"}
            title={details}
            className="inline-flex items-center gap-1.5 whitespace-nowrap rounded-lg border border-indigo-200 bg-indigo-50 px-2.5 py-1 text-xs font-semibold text-indigo-700 hover:bg-indigo-100 disabled:opacity-60"
          >
            {state.kind === "loading" ? (
              <Loader2 className="h-3.5 w-3.5 animate-spin" />
            ) : state.kind === "error" ? (
              <RotateCcw className="h-3.5 w-3.5" />
            ) : (
              <Play className="h-3.5 w-3.5" />
            )}
            {state.kind === "error" ? "Retry" : "Play"}
            <span className="font-normal text-indigo-500 tabular-nums">{length}</span>
          </button>
        ) : (
          <button
            type="button"
            onClick={download}
            title={`${details}. Browsers can't play ${format}; open the file in a media player such as VLC.`}
            className="inline-flex items-center gap-1.5 whitespace-nowrap rounded-lg border border-slate-200 bg-white px-2.5 py-1 text-xs font-semibold text-slate-700 hover:bg-slate-50"
          >
            <Download className="h-3.5 w-3.5" /> Download {format}
            <span className="font-normal text-slate-500 tabular-nums">{length}</span>
          </button>
        )}
      </div>
      {state.kind === "error" && (
        <span className="inline-flex items-center gap-1 text-[11px] text-rose-700">
          <AlertTriangle className="h-3 w-3" /> {state.message}
        </span>
      )}
      {!compact && state.kind !== "error" && (
        <span className="text-[11px] text-slate-400">{details}</span>
      )}
    </div>
  );
}

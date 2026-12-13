"use client";

import React, { useEffect, useRef } from "react";
import "leaflet/dist/leaflet.css";
import { KIND_LABEL, timeAgo } from "@/lib/location";
import { LocationPoint, MOCKED_MARKER, STATUS_META, TeamMember } from "@/lib/live-dashboard";

export interface MapFocus {
  lat: number;
  lng: number;
  key: number; // bump to re-trigger the same coordinates
}

interface LiveMapProps {
  members: TeamMember[];
  selectedId: string | null;
  trail: LocationPoint[];
  focus: MapFocus | null;
  onSelect: (callerId: string) => void;
  className?: string;
}

function escapeHtml(s: string): string {
  return s.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]!);
}

/** Open Google Maps at the given coordinates in a new tab. */
function openInGoogleMaps(lat: number, lng: number): void {
  if (typeof window === "undefined") return;
  window.open(
    `https://www.google.com/maps/search/?api=1&query=${lat},${lng}`,
    "_blank",
    "noopener,noreferrer"
  );
}

/**
 * Leaflet map of each caller's last reported position. Leaflet touches `window`,
 * so it is imported lazily on the client.
 */
export default function LiveMap({ members, selectedId, trail, focus, onSelect, className }: LiveMapProps) {
  const el = useRef<HTMLDivElement | null>(null);
  const mapRef = useRef<any>(null);
  const leafletRef = useRef<any>(null);
  const layerRef = useRef<any>(null);
  const didFitRef = useRef(false);
  const onSelectRef = useRef(onSelect);
  onSelectRef.current = onSelect;
  const [ready, setReady] = React.useState(false);

  // Create the map once
  useEffect(() => {
    let cancelled = false;
    (async () => {
      const L = (await import("leaflet")).default;
      if (cancelled || !el.current || mapRef.current) return;
      leafletRef.current = L;
      const map = L.map(el.current, { zoomControl: true }).setView([20.5937, 78.9629], 4);
      L.tileLayer("https://tile.openstreetmap.org/{z}/{x}/{y}.png", {
        maxZoom: 19,
        attribution: '&copy; <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a> contributors',
      }).addTo(map);
      layerRef.current = L.layerGroup().addTo(map);
      mapRef.current = map;
      setReady(true);
    })();
    return () => {
      cancelled = true;
      mapRef.current?.remove();
      mapRef.current = null;
    };
  }, []);

  // Draw markers, the selected caller's trail, and the accuracy circle
  useEffect(() => {
    const L = leafletRef.current;
    const map = mapRef.current;
    const layer = layerRef.current;
    if (!ready || !L || !map || !layer) return;
    layer.clearLayers();

    if (selectedId && trail.length > 0) {
      if (trail.length > 1) {
        L.polyline(
          trail.map((p) => [p.latitude, p.longitude]),
          { color: STATUS_META.on_call.marker, weight: 2, dashArray: "4 6", opacity: 0.7 }
        ).addTo(layer);
      }
      trail.forEach((p, i) =>
        L.circleMarker([p.latitude, p.longitude], {
          radius: 5,
          color: "#ffffff",
          weight: 2,
          fillColor: p.is_mocked ? MOCKED_MARKER : STATUS_META.on_call.marker,
          fillOpacity: 1,
        })
          .bindTooltip(
            `${i + 1}. ${KIND_LABEL[p.kind]} · ${new Date(p.captured_at).toLocaleTimeString([], {
              hour: "2-digit",
              minute: "2-digit",
            })}${p.is_mocked ? " · fake GPS reported" : ""}<br/><em>Click to open in Google Maps</em>`
          )
          .on("click", () => openInGoogleMaps(p.latitude, p.longitude))
          .addTo(layer)
      );
    }

    const bounds: [number, number][] = [];
    members.forEach((m) => {
      if (m.latitude == null || m.longitude == null) return;
      const isSel = m.caller_id === selectedId;
      const meta = STATUS_META[m.status];
      if (isSel && m.accuracy_m) {
        L.circle([m.latitude, m.longitude], {
          radius: m.accuracy_m,
          color: meta.marker,
          weight: 1,
          fillOpacity: 0.08,
        }).addTo(layer);
      }
      const marker = L.circleMarker([m.latitude, m.longitude], {
        radius: isSel ? 12 : 9,
        color: m.is_mocked ? MOCKED_MARKER : isSel ? "#1e1b4b" : "#ffffff",
        weight: m.is_mocked || isSel ? 3 : 2,
        fillColor: meta.marker,
        fillOpacity: 0.95,
      }).addTo(layer);
      const tip =
        `<strong>${escapeHtml(m.full_name)}</strong><br/>${meta.label}` +
        (m.current_lead_name ? ` · calling ${escapeHtml(m.current_lead_name)}` : "") +
        `<br/>${m.location_kind ? KIND_LABEL[m.location_kind] : "Location"} · ${timeAgo(m.location_captured_at!)}` +
        (m.is_mocked ? `<br/><span style="color:${MOCKED_MARKER};font-weight:600">Fake GPS reported</span>` : "") +
        `<br/><em>Click to open in Google Maps</em>`;
      marker.bindTooltip(tip, { direction: "top", offset: [0, -8] });
      marker.on("click", () => {
        onSelectRef.current(m.caller_id);
        openInGoogleMaps(m.latitude!, m.longitude!);
      });
      bounds.push([m.latitude, m.longitude]);
    });

    if (!didFitRef.current && bounds.length > 0) {
      map.fitBounds(bounds, { padding: [48, 48], maxZoom: 14 });
      didFitRef.current = true;
    }
  }, [ready, members, selectedId, trail]);

  // Fly to a requested point (caller selected, or a call's location clicked)
  useEffect(() => {
    if (!ready || !focus || !mapRef.current) return;
    mapRef.current.flyTo([focus.lat, focus.lng], Math.max(mapRef.current.getZoom(), 14), { duration: 0.6 });
  }, [ready, focus]);

  return (
    <div className={`relative ${className ?? ""}`}>
      <div ref={el} className="absolute inset-0 z-0" aria-label="Map of caller locations" role="region" />
      <div className="absolute bottom-3 left-3 z-[400] bg-white/95 backdrop-blur rounded-lg border border-slate-200 px-3 py-2 text-[11px] text-slate-600 space-y-1 shadow-sm">
        {(["on_call", "on_duty", "off_duty"] as const).map((s) => (
          <div key={s} className="flex items-center gap-2">
            <span className="h-2.5 w-2.5 rounded-full" style={{ background: STATUS_META[s].marker }} />
            {STATUS_META[s].label}
          </div>
        ))}
        <div className="flex items-center gap-2">
          <span className="h-2.5 w-2.5 rounded-full border-2" style={{ borderColor: MOCKED_MARKER }} />
          Fake GPS reported
        </div>
      </div>
    </div>
  );
}

import { NextRequest, NextResponse } from "next/server";
import { createClient } from "@/lib/supabase/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { SIGNED_URL_TTL_SECONDS, isUuid } from "@/lib/recordings";

const BUCKET = "call-recordings";

/**
 * GET /api/recordings/:id            -> { url, expires_in, mime_type }  (inline playback)
 * GET /api/recordings/:id?download=1 -> same, but the link downloads the file
 *
 * Owners only. The audio bucket is private; this signs a short-lived URL with
 * the service role after checking the caller's role, and logs every access.
 */
export async function GET(req: NextRequest, { params }: { params: Promise<{ id: string }> }) {
  try {
    const { id } = await params;
    if (!isUuid(id)) {
      return NextResponse.json({ error: "Invalid recording id." }, { status: 400 });
    }

    const supabase = await createClient();
    const {
      data: { user },
    } = await supabase.auth.getUser();
    if (!user) {
      return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
    }

    const admin = createAdminClient();

    // Check the role with the service role so a stale or tampered RLS view can't widen access.
    const { data: profile } = await admin
      .from("profiles")
      .select("role, is_active")
      .eq("id", user.id)
      .maybeSingle();
    if (profile?.role !== "owner" || profile?.is_active === false) {
      return NextResponse.json({ error: "Forbidden: Owner only" }, { status: 403 });
    }

    const { data: recording, error: recError } = await admin
      .from("call_recordings")
      .select("id, call_id, storage_path, mime_type, caller_id, created_at")
      .eq("id", id)
      .maybeSingle();
    if (recError) {
      return NextResponse.json({ error: recError.message }, { status: 400 });
    }
    if (!recording) {
      return NextResponse.json({ error: "Recording not found." }, { status: 404 });
    }

    const download = req.nextUrl.searchParams.get("download") === "1";
    const ext = recording.storage_path.split(".").pop() ?? "audio";
    const fileName = `call-${recording.created_at.slice(0, 10)}-${recording.call_id.slice(0, 8)}.${ext}`;

    const { data: signed, error: signError } = await admin.storage
      .from(BUCKET)
      .createSignedUrl(recording.storage_path, SIGNED_URL_TTL_SECONDS, download ? { download: fileName } : undefined);
    if (signError || !signed?.signedUrl) {
      return NextResponse.json(
        { error: signError?.message ?? "Recording file is missing from storage." },
        { status: 404 }
      );
    }

    const { error: logError } = await admin.from("call_recording_access_log").insert({
      recording_id: recording.id,
      call_id: recording.call_id,
      accessed_by: user.id,
    });
    if (logError) {
      // Never hand out audio without an audit trail.
      return NextResponse.json({ error: "Could not record access; try again." }, { status: 500 });
    }

    return NextResponse.json(
      { url: signed.signedUrl, expires_in: SIGNED_URL_TTL_SECONDS, mime_type: recording.mime_type },
      { headers: { "Cache-Control": "no-store" } }
    );
  } catch (err: unknown) {
    const message = err instanceof Error ? err.message : "Internal Server Error";
    return NextResponse.json({ error: message }, { status: 500 });
  }
}

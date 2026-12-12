// scripts/purge-call-recordings.ts
// Deletes call recordings older than the retention period (settings.call_recording.retention_days,
// default 90 days), plus any uploaded audio that was never attached to a call (older than 2 days).
// Run daily, e.g. from cron:  npm run purge:recordings
//
// Options:
//   --days=N     override the retention period for this run
//   --dry-run    list what would be deleted without deleting anything

import { createClient } from "@supabase/supabase-js";
import * as dotenv from "dotenv";
import * as path from "path";

dotenv.config({ path: path.resolve(process.cwd(), ".env.local") });
dotenv.config({ path: path.resolve(process.cwd(), ".env") });

const BUCKET = "call-recordings";
const BATCH = 100;
const ORPHAN_GRACE_MS = 2 * 24 * 60 * 60 * 1000;

async function main() {
  const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const serviceRoleKey = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!supabaseUrl || !serviceRoleKey) {
    console.error("NEXT_PUBLIC_SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY must be set in .env or .env.local");
    process.exit(1);
  }

  const args = process.argv.slice(2);
  const dryRun = args.includes("--dry-run");
  const daysArg = args.find((a) => a.startsWith("--days="))?.split("=")[1];

  const supabase = createClient(supabaseUrl, serviceRoleKey, {
    auth: { autoRefreshToken: false, persistSession: false },
  });

  let retentionDays = 90;
  const { data: setting } = await supabase
    .from("settings")
    .select("value")
    .eq("key", "call_recording")
    .maybeSingle();
  const configured = Number((setting?.value as { retention_days?: number } | null)?.retention_days);
  if (Number.isFinite(configured) && configured > 0) retentionDays = configured;
  if (daysArg !== undefined) {
    const parsed = Number(daysArg);
    if (!Number.isInteger(parsed) || parsed < 1) {
      console.error("--days must be a whole number of at least 1");
      process.exit(1);
    }
    retentionDays = parsed;
  }

  const cutoff = new Date(Date.now() - retentionDays * 24 * 60 * 60 * 1000).toISOString();
  console.log(`Retention: ${retentionDays} days (deleting recordings created before ${cutoff})${dryRun ? " [dry run]" : ""}`);

  // 1. Expired recordings: remove the audio first, then the row.
  let expired = 0;
  for (;;) {
    const { data: rows, error } = await supabase
      .from("call_recordings")
      .select("id, storage_path")
      .lt("created_at", cutoff)
      .order("created_at", { ascending: true })
      .limit(BATCH);
    if (error) throw new Error(`Listing expired recordings failed: ${error.message}`);
    if (!rows || rows.length === 0) break;

    if (dryRun) {
      rows.forEach((r) => console.log(`  would delete ${r.storage_path}`));
      expired += rows.length;
      break;
    }

    const { error: removeError } = await supabase.storage
      .from(BUCKET)
      .remove(rows.map((r) => r.storage_path));
    if (removeError) throw new Error(`Deleting audio failed: ${removeError.message}`);

    const { error: deleteError } = await supabase
      .from("call_recordings")
      .delete()
      .in("id", rows.map((r) => r.id));
    if (deleteError) throw new Error(`Deleting recording rows failed: ${deleteError.message}`);

    expired += rows.length;
    if (rows.length < BATCH) break;
  }
  console.log(`${dryRun ? "Would delete" : "Deleted"} ${expired} expired recording(s).`);

  // 2. Orphans: audio uploaded by the app but never attached to a call.
  const { data: folders, error: folderError } = await supabase.storage
    .from(BUCKET)
    .list("", { limit: 1000 });
  if (folderError) throw new Error(`Listing caller folders failed: ${folderError.message}`);

  // List everything first, then delete, so deletions don't shift the paging offsets.
  const unattached: string[] = [];
  for (const folder of folders ?? []) {
    if (folder.id) continue; // a file at the bucket root, not a caller folder
    for (let offset = 0; ; offset += 1000) {
      const { data: files, error } = await supabase.storage
        .from(BUCKET)
        .list(folder.name, { limit: 1000, offset, sortBy: { column: "created_at", order: "asc" } });
      if (error) throw new Error(`Listing ${folder.name} failed: ${error.message}`);
      if (!files || files.length === 0) break;

      const oldPaths = files
        .filter((f) => f.id && f.created_at && Date.now() - new Date(f.created_at).getTime() > ORPHAN_GRACE_MS)
        .map((f) => `${folder.name}/${f.name}`);

      if (oldPaths.length > 0) {
        const { data: attached, error: attachedError } = await supabase
          .from("call_recordings")
          .select("storage_path")
          .in("storage_path", oldPaths);
        if (attachedError) throw new Error(`Checking attached recordings failed: ${attachedError.message}`);
        const attachedSet = new Set((attached ?? []).map((r) => r.storage_path));
        unattached.push(...oldPaths.filter((p) => !attachedSet.has(p)));
      }
      if (files.length < 1000) break;
    }
  }

  if (dryRun) {
    unattached.forEach((p) => console.log(`  would delete unattached ${p}`));
  } else {
    for (let i = 0; i < unattached.length; i += BATCH) {
      const { error: removeError } = await supabase.storage.from(BUCKET).remove(unattached.slice(i, i + BATCH));
      if (removeError) throw new Error(`Deleting unattached audio failed: ${removeError.message}`);
    }
  }
  const orphans = unattached.length;
  console.log(`${dryRun ? "Would delete" : "Deleted"} ${orphans} unattached file(s).`);
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});

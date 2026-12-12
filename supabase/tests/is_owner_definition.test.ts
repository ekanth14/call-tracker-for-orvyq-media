// supabase/tests/is_owner_definition.test.ts
// Static guard for 20261212000000_fix_is_owner.sql: the effective is_owner()
// definition must never test current_user again. Inside a SECURITY DEFINER
// function current_user is always the function owner, so such a check makes
// every signed-in user an owner. Runs without a database.
//
// The behavioural test is supabase/tests/is_owner_regression.sql.

import { describe, it, expect } from "vitest";
import * as fs from "fs";
import * as path from "path";

const root = path.resolve(__dirname, "..");

/** Body (between the dollar quotes) of the LAST is_owner() definition in `sql`. */
function lastIsOwnerBody(sql: string): string | null {
  const at = sql.lastIndexOf("FUNCTION public.is_owner()");
  if (at < 0) return null;
  const open = sql.indexOf("$$", at);
  const close = sql.indexOf("$$", open + 2);
  return open < 0 || close < 0 ? null : sql.slice(open + 2, close);
}

function assertSafe(body: string | null, where: string) {
  expect(body, `no is_owner() definition found in ${where}`).not.toBeNull();
  const code = body!.replace(/--.*$/gm, ""); // ignore comments
  expect(code, `${where}: is_owner() must not use current_user`).not.toMatch(/\bcurrent_user\b/i);
  // A direct-session (session_user) shortcut is only safe when gated on the absence of API JWT claims.
  if (/\bsession_user\b/i.test(code)) {
    expect(code, `${where}: session_user check must require empty request.jwt.claims`).toMatch(
      /current_setting\('request\.jwt\.claims',\s*true\)/
    );
  }
  expect(code, `${where}: owner role check missing`).toMatch(/get_current_user_role\(\)\s*=\s*'owner'/);
}

describe("is_owner() definition", () => {
  it("latest migration that defines is_owner() is safe", () => {
    const dir = path.join(root, "migrations");
    const files = fs.readdirSync(dir).filter((f) => f.endsWith(".sql")).sort();
    const defining = files.filter((f) => fs.readFileSync(path.join(dir, f), "utf8").includes("FUNCTION public.is_owner()"));
    const latest = defining[defining.length - 1]!;
    assertSafe(lastIsOwnerBody(fs.readFileSync(path.join(dir, latest), "utf8")), latest);
  });

  it("combined_migrations.sql ends with a safe is_owner()", () => {
    const sql = fs.readFileSync(path.join(root, "combined_migrations.sql"), "utf8");
    assertSafe(lastIsOwnerBody(sql), "combined_migrations.sql");
  });

  it("would have caught the original bug", () => {
    const broken = `CREATE OR REPLACE FUNCTION public.is_owner() RETURNS BOOLEAN AS $$
      SELECT (COALESCE(auth.role(), '') = 'service_role'
        OR current_user IN ('postgres', 'service_role', 'supabase_admin')
        OR COALESCE((public.get_current_user_role() = 'owner'), false));
    $$ LANGUAGE sql STABLE SECURITY DEFINER;`;
    expect(() => assertSafe(lastIsOwnerBody(broken), "broken sample")).toThrow(/current_user/);
  });
});

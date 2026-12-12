-- supabase/tests/call_recordings_regression.sql
-- Access checks for call recordings (20261212000003_call_recordings.sql).
-- Runs inside one transaction and ROLLS BACK: safe on a real project.
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=0 -f supabase/tests/call_recordings_regression.sql
-- Every line printed must be "PASS ..."; any "FAIL ..." warning is a regression.
-- It simulates API requests with SET ROLE + request.jwt.claims, as PostgREST does.
begin;
\set QUIET on
\pset pager off
-- ---------- test helpers (test DB only) ----------
create function pg_temp.t_expect_error(p_sql text, p_expected text, p_label text) returns void language plpgsql as $$
begin
  execute p_sql;
  raise warning 'FAIL % : no error (expected "%")', p_label, p_expected;
exception when others then
  if position(lower(p_expected) in lower(sqlerrm)) > 0 then raise notice 'PASS % (%)', p_label, sqlerrm;
  else raise warning 'FAIL % : got "%" expected "%"', p_label, sqlerrm, p_expected; end if;
end $$;
create function pg_temp.t_assert(p_ok boolean, p_label text) returns void language plpgsql as $$
begin if coalesce(p_ok,false) then raise notice 'PASS %', p_label; else raise warning 'FAIL %', p_label; end if; end $$;

-- ---------- seed ----------
update public.settings set value = jsonb_set(value, '{enabled}', 'true') where key = 'call_recording';
insert into auth.users(id,email) values
 ('7e570000-0000-0000-0000-0000000000a1','recording-test-owner@example.test'),
 ('7e570000-0000-0000-0000-0000000000b1','recording-test-asha@example.test'),
 ('7e570000-0000-0000-0000-0000000000b2','recording-test-vikram@example.test') on conflict do nothing;
insert into profiles(id, full_name, role, email) values
 ('7e570000-0000-0000-0000-0000000000a1','Owner','owner','recording-test-owner@example.test'),
 ('7e570000-0000-0000-0000-0000000000b1','Asha','caller','recording-test-asha@example.test'),
 ('7e570000-0000-0000-0000-0000000000b2','Vikram','caller','recording-test-vikram@example.test')
on conflict (id) do update set role = excluded.role, full_name = excluded.full_name;
insert into leads(id, phone_e164, name, assigned_to) values
 ('7e570000-0000-0000-0000-00000000f001','+919000000101','Arjun (test)','7e570000-0000-0000-0000-0000000000b1'),
 ('7e570000-0000-0000-0000-00000000f002','+919000000102','Neha (test)','7e570000-0000-0000-0000-0000000000b2');
insert into dial_attempts(id, lead_id, caller_id, dialed_at, status) values
 ('7e570000-0000-0000-0000-0000000000d1','7e570000-0000-0000-0000-00000000f001','7e570000-0000-0000-0000-0000000000b1','2026-12-12 05:00:00+00','closed'),
 ('7e570000-0000-0000-0000-0000000000d2','7e570000-0000-0000-0000-00000000f001','7e570000-0000-0000-0000-0000000000b1','2026-12-12 06:00:00+00','closed'),
 ('7e570000-0000-0000-0000-0000000000d3','7e570000-0000-0000-0000-00000000f002','7e570000-0000-0000-0000-0000000000b2','2026-12-12 05:30:00+00','closed');
insert into calls(id, lead_id, caller_id, source, status, initiated_at, ended_at, talk_secs) values
 ('7e570000-0000-0000-0000-0000000000c1','7e570000-0000-0000-0000-00000000f001','7e570000-0000-0000-0000-0000000000b1','device_log','closed','2026-12-12 05:00:00+00','2026-12-12 05:03:00+00',170),
 ('7e570000-0000-0000-0000-0000000000c3','7e570000-0000-0000-0000-00000000f002','7e570000-0000-0000-0000-0000000000b2','device_log','closed','2026-12-12 05:30:00+00','2026-12-12 05:31:00+00',55);

\set B1 '7e570000-0000-0000-0000-0000000000b1'
\set B2 '7e570000-0000-0000-0000-0000000000b2'
\set D1 '7e570000-0000-0000-0000-0000000000d1'

-- ---------- caller Asha ----------
set role authenticated;
select set_config('request.jwt.claims','{"sub":"7e570000-0000-0000-0000-0000000000b1","role":"authenticated"}',false) \gset
\echo '== caller (Asha) storage uploads'
insert into storage.objects(bucket_id,name,owner_id,metadata) values
 ('call-recordings','7e570000-0000-0000-0000-0000000000b1/7e570000-0000-0000-0000-0000000000d1.m4a','7e570000-0000-0000-0000-0000000000b1','{"size":182345,"mimetype":"audio/mp4"}');
select pg_temp.t_assert(true, 'caller can upload into own folder');
select pg_temp.t_expect_error($$insert into storage.objects(bucket_id,name,metadata) values ('call-recordings','7e570000-0000-0000-0000-0000000000b2/x.m4a','{"size":1}')$$, 'row-level security', 'caller cannot upload into another caller''s folder');
select pg_temp.t_expect_error($$insert into storage.objects(bucket_id,name,metadata) values ('call-recordings','x.m4a','{"size":1}')$$, 'row-level security', 'caller cannot upload to bucket root');
select pg_temp.t_assert((select count(*) from storage.objects where bucket_id='call-recordings') = 1, 'caller sees only own object');

\echo '== attach_call_recording'
select pg_temp.t_expect_error($$select attach_call_recording('7e570000-0000-0000-0000-0000000000d2','7e570000-0000-0000-0000-0000000000b1/7e570000-0000-0000-0000-0000000000d2.m4a','audio/mp4',100,10,now(),'number_in_name')$$, 'CALL_NOT_SUBMITTED', 'attach refused before dialog submitted');
select pg_temp.t_expect_error($$select attach_call_recording('7e570000-0000-0000-0000-0000000000d3','7e570000-0000-0000-0000-0000000000b1/7e570000-0000-0000-0000-0000000000d3.m4a','audio/mp4',100,10,now(),'number_in_name')$$, 'Dial attempt not found', 'attach refused for another caller''s call');
select pg_temp.t_expect_error($$select attach_call_recording('7e570000-0000-0000-0000-0000000000d1','7e570000-0000-0000-0000-0000000000b2/7e570000-0000-0000-0000-0000000000d1.m4a','audio/mp4',100,10,now(),'number_in_name')$$, 'Invalid storage path', 'attach refused for a path outside own folder');
select pg_temp.t_expect_error($$select attach_call_recording('7e570000-0000-0000-0000-0000000000d1','7e570000-0000-0000-0000-0000000000b1/7e570000-0000-0000-0000-0000000000d1.mp3','audio/mpeg',100,10,now(),'number_in_name')$$, 'not found in storage', 'attach refused when file was not uploaded');
select pg_temp.t_expect_error($$select attach_call_recording('7e570000-0000-0000-0000-0000000000d1','7e570000-0000-0000-0000-0000000000b1/7e570000-0000-0000-0000-0000000000d1.m4a','audio/mp4',100,10,now(),'guess')$$, 'Invalid match method', 'attach refused for unknown match method');
select (r->>'success')::bool ok, (r->>'duplicate')::bool dup into temp recording_test_a1 from attach_call_recording(:'D1', '7e570000-0000-0000-0000-0000000000b1/7e570000-0000-0000-0000-0000000000d1.m4a', 'audio/x-fake', 999, 172, now() - interval '1 hour', 'number_in_name', 'Recordings/Call/Call recording +919876543210_261212_103000.m4a') r;
select pg_temp.t_assert((select ok and not dup from recording_test_a1), 'attach succeeds for own submitted call');
select pg_temp.t_assert((select count(*) = 1 from attach_call_recording(:'D1', '7e570000-0000-0000-0000-0000000000b1/7e570000-0000-0000-0000-0000000000d1.m4a', 'audio/mp4', 1, 1, now(), 'number_in_name') r where (r->>'duplicate')::bool), 'repeat attach is idempotent (duplicate=true)');
select pg_temp.t_assert((select size_bytes = 182345 and mime_type = 'audio/mp4' and duration_seconds = 172 from call_recordings), 'size/type taken from stored object, not client');
select pg_temp.t_expect_error($$insert into call_recordings(call_id, caller_id, storage_path, mime_type, size_bytes, match_method) values ('7e570000-0000-0000-0000-0000000000c3','7e570000-0000-0000-0000-0000000000b1','x','audio/mp4',1,'number_in_name')$$, 'permission denied', 'caller cannot insert rows directly');
select pg_temp.t_expect_error($$delete from call_recordings$$, 'permission denied', 'caller cannot delete rows');
select pg_temp.t_assert((select count(*) = 1 from call_recordings), 'caller sees own recording row');
select pg_temp.t_expect_error($$select set_call_recording_settings(false)$$, 'owner only', 'caller cannot switch recording off');
select pg_temp.t_expect_error($$insert into call_recording_access_log(call_id) values (gen_random_uuid())$$, 'permission denied', 'caller cannot write access log');
select pg_temp.t_assert((select count(*) = 0 from call_recording_access_log), 'caller cannot read access log');

-- ---------- caller Vikram ----------
select set_config('request.jwt.claims','{"sub":"7e570000-0000-0000-0000-0000000000b2","role":"authenticated"}',false) \gset
\echo '== other caller (Vikram)'
select pg_temp.t_assert((select count(*) = 0 from call_recordings), 'other caller sees no recordings of Asha');
select pg_temp.t_assert((select count(*) = 0 from storage.objects where bucket_id='call-recordings'), 'other caller cannot see Asha''s audio file');

-- ---------- owner ----------
select set_config('request.jwt.claims','{"sub":"7e570000-0000-0000-0000-0000000000a1","role":"authenticated"}',false) \gset
\echo '== owner'
select pg_temp.t_assert((select count(*) = 1 from call_recordings), 'owner sees all recording rows');
select pg_temp.t_assert((select recording_path is not null from calls where id = '7e570000-0000-0000-0000-0000000000c1'), 'calls.recording_path kept in step');
select pg_temp.t_assert((select count(*) = 0 from storage.objects where bucket_id='call-recordings'), 'owner cannot read audio directly (server signs URLs)');
select pg_temp.t_assert((select (r->>'enabled')::bool = false from set_call_recording_settings(false) r), 'owner can switch recording off');
select pg_temp.t_expect_error($$select set_call_recording_settings(true, 0)$$, 'between 1 and 3650', 'retention validated');

-- ---------- recording switched off ----------
select set_config('request.jwt.claims','{"sub":"7e570000-0000-0000-0000-0000000000b2","role":"authenticated"}',false) \gset
\echo '== recording off'
select pg_temp.t_assert(not is_call_recording_enabled(), 'callers see recording is off');
select pg_temp.t_expect_error($$insert into storage.objects(bucket_id,name,metadata) values ('call-recordings','7e570000-0000-0000-0000-0000000000b2/7e570000-0000-0000-0000-0000000000d3.m4a','{"size":5}')$$, 'row-level security', 'uploads blocked while off');
select pg_temp.t_expect_error($$select attach_call_recording('7e570000-0000-0000-0000-0000000000d3','7e570000-0000-0000-0000-0000000000b2/7e570000-0000-0000-0000-0000000000d3.m4a','audio/mp4',100,10,now(),'number_in_name')$$, 'RECORDING_DISABLED', 'attach blocked while off');

select set_config('request.jwt.claims','{"sub":"7e570000-0000-0000-0000-0000000000a1","role":"authenticated"}',false) \gset
select pg_temp.t_assert((select (r->>'enabled')::bool and (r->>'retention_days')::int = 30 from set_call_recording_settings(true, 30) r), 'owner switches back on with 30-day retention');

-- ---------- anon / service ----------
reset role; select set_config('request.jwt.claims','',false) \gset
set role anon;
\echo '== anon'
select pg_temp.t_expect_error($$select attach_call_recording('7e570000-0000-0000-0000-0000000000d1','x','audio/mp4',1,1,now(),'number_in_name')$$, 'permission denied', 'anon cannot attach');
select pg_temp.t_expect_error($$select set_call_recording_settings(false)$$, 'permission denied', 'anon cannot change settings');
select pg_temp.t_assert((select count(*) = 0 from call_recordings), 'anon sees no recordings');
reset role;
set role service_role;
\echo '== service role'
insert into call_recording_access_log(recording_id, call_id, accessed_by) select id, call_id, '7e570000-0000-0000-0000-0000000000a1' from call_recordings;
select pg_temp.t_assert((select count(*) = 1 from call_recording_access_log), 'service role writes access log');
reset role;

rollback;
\echo 'call recordings regression finished (all changes rolled back)'

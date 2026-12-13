-- 20261212000006_add_lead_city.sql
-- Add the missing leads.city column.
--
-- Every layer of the app already expects this column: the Flutter LeadModel
-- (city field, queue search, lead card), the web portal leads page and its
-- /api/leads route (updates.city), the caller page's lead query
-- (.select('... company, city, status ...')) and the admin_update_lead() RPC
-- (20261020000002) all read or write leads.city. No earlier migration created
-- it, so a database built from the migrations alone was missing it and those
-- PostgREST selects failed. This adds it as a nullable free-text field,
-- matching how the app treats it (String? / string | null).

ALTER TABLE public.leads ADD COLUMN IF NOT EXISTS city TEXT;

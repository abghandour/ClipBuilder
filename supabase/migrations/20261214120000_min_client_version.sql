-- Loosen the Team Sync schema gate: a client syncs with any server at or above
-- its own schema, down to min_client_version. Schemas 16 to 18 only added
-- tables, so clients from 15 up are compatible. Raise this column (not just
-- version) when a migration breaks older clients. schema_version stays 18.
ALTER TABLE public.schema_version ADD COLUMN min_client_version integer;
UPDATE public.schema_version SET min_client_version = 15 WHERE id = 1;
GRANT SELECT (min_client_version) ON public.schema_version TO authenticated;

-- Keep-alive target for the scheduled ping (.github/workflows/supabase-keep-alive.yml):
-- one real query so the free-plan project does not pause after a quiet week.
CREATE FUNCTION public.keep_alive() RETURNS timestamptz
LANGUAGE sql STABLE SET search_path = '' AS $$ SELECT now() $$;
REVOKE ALL ON FUNCTION public.keep_alive() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.keep_alive() TO anon, authenticated;

-- "N new from team" (docs/Team-Sync-Cadence-Plan.md, phase 2): counts rows
-- teammates wrote after the caller's pull cursors, without sending them.
-- cursors: {"<synced table>": "<server_updated_at>" | null}. Only tables in
-- public with the sync columns are read; others are ignored. SECURITY
-- INVOKER, so each table's RLS applies; membership is checked up front too.
-- Additive: released clients never call it and schema_version stays.

CREATE OR REPLACE FUNCTION public.team_changes_since(team_id uuid, profile_id uuid, cursors jsonb)
RETURNS integer
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path = '' AS $$
DECLARE
    entry record;
    since timestamptz;
    found integer;
    total integer := 0;
BEGIN
    IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
    IF NOT public.is_team_member(team_changes_since.team_id) THEN RAISE EXCEPTION 'Team membership required'; END IF;
    IF jsonb_typeof(cursors) <> 'object' THEN RAISE EXCEPTION 'cursors must be an object'; END IF;
    FOR entry IN
        SELECT c.key AS name, c.value AS cursor
          FROM jsonb_each(cursors) c
         WHERE (SELECT count(*) FROM information_schema.columns ic
                 WHERE ic.table_schema = 'public' AND ic.table_name = c.key
                   AND ic.column_name IN ('team_id', 'profile_id', 'server_updated_at', 'updated_by')) = 4
    LOOP
        since := CASE WHEN jsonb_typeof(entry.cursor) = 'string' THEN (entry.cursor #>> '{}')::timestamptz
                      ELSE '-infinity'::timestamptz END;
        EXECUTE format('SELECT count(*) FROM public.%I t WHERE t.team_id = $1 AND t.profile_id = $2
                          AND t.server_updated_at > $3 AND t.updated_by IS DISTINCT FROM auth.uid()', entry.name)
           INTO found USING team_changes_since.team_id, team_changes_since.profile_id, since;
        total := total + found;
    END LOOP;
    RETURN total;
END;
$$;
REVOKE ALL ON FUNCTION public.team_changes_since(uuid, uuid, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.team_changes_since(uuid, uuid, jsonb) TO authenticated;

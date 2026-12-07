-- Fixes to who is who in fight footage: at at_time, the person whose box holds (x, y)
-- (0...1, top-left) is person_key, the portable people.key. video_id carries videos.sync_id.
-- Apply only with the release that ships the schema 18 client.

CREATE TABLE public.fighter_bindings (
    sync_id uuid PRIMARY KEY,
    team_id uuid NOT NULL REFERENCES public.teams(id),
    profile_id uuid NOT NULL,
    "video_id" uuid,
    "binding_key" text,
    "at_time" double precision,
    "x" double precision,
    "y" double precision,
    "person_key" text,
    "created_at" double precision,
    server_updated_at timestamptz NOT NULL,
    updated_by uuid NOT NULL REFERENCES auth.users(id),
    deleted_at timestamptz
);
CREATE INDEX fighter_bindings_pull ON public.fighter_bindings (team_id, profile_id, server_updated_at, sync_id);
CREATE TRIGGER fighter_bindings_stamp BEFORE INSERT OR UPDATE ON public.fighter_bindings
    FOR EACH ROW EXECUTE FUNCTION public.stamp_sync_row();
ALTER TABLE public.fighter_bindings ENABLE ROW LEVEL SECURITY;
CREATE POLICY member_read ON public.fighter_bindings FOR SELECT TO authenticated USING (public.is_team_member(team_id));
CREATE POLICY member_insert ON public.fighter_bindings FOR INSERT TO authenticated WITH CHECK (public.is_team_member(team_id));
CREATE POLICY member_update ON public.fighter_bindings FOR UPDATE TO authenticated
    USING (public.is_team_member(team_id)) WITH CHECK (public.is_team_member(team_id));
REVOKE ALL ON public.fighter_bindings FROM anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON public.fighter_bindings TO authenticated;

UPDATE public.schema_version SET version = 18 WHERE id = 1;

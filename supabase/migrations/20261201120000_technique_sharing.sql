-- Saved technique analyses: one row per run, its moments and drawings in review_json.
-- video_id carries videos.sync_id; focus_key is the portable people.key.
-- Apply only with the release that ships the schema 17 client.

CREATE TABLE public.technique_analyses (
    sync_id uuid PRIMARY KEY,
    team_id uuid NOT NULL REFERENCES public.teams(id),
    profile_id uuid NOT NULL,
    "video_id" uuid,
    "analysis_key" text,
    "range_start" double precision,
    "range_end" double precision,
    "depth" text,
    "focus_key" text,
    "review_json" text,
    "provider" text,
    "model" text,
    "created_at" double precision,
    "updated_at" double precision,
    server_updated_at timestamptz NOT NULL,
    updated_by uuid NOT NULL REFERENCES auth.users(id),
    deleted_at timestamptz
);
CREATE INDEX technique_analyses_pull ON public.technique_analyses (team_id, profile_id, server_updated_at, sync_id);
CREATE TRIGGER technique_analyses_stamp BEFORE INSERT OR UPDATE ON public.technique_analyses
    FOR EACH ROW EXECUTE FUNCTION public.stamp_sync_row();
ALTER TABLE public.technique_analyses ENABLE ROW LEVEL SECURITY;
CREATE POLICY member_read ON public.technique_analyses FOR SELECT TO authenticated USING (public.is_team_member(team_id));
CREATE POLICY member_insert ON public.technique_analyses FOR INSERT TO authenticated WITH CHECK (public.is_team_member(team_id));
CREATE POLICY member_update ON public.technique_analyses FOR UPDATE TO authenticated
    USING (public.is_team_member(team_id)) WITH CHECK (public.is_team_member(team_id));
REVOKE ALL ON public.technique_analyses FROM anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON public.technique_analyses TO authenticated;

-- Drawings on the source (the telestrator): one row each, the figures, overlay text
-- and script in drawing_json. No natural key; a row keeps its random sync_id.
CREATE TABLE public.telestrations (
    sync_id uuid PRIMARY KEY,
    team_id uuid NOT NULL REFERENCES public.teams(id),
    profile_id uuid NOT NULL,
    "video_id" uuid,
    "at_time" double precision,
    "drawing_json" text,
    "updated_at" double precision,
    server_updated_at timestamptz NOT NULL,
    updated_by uuid NOT NULL REFERENCES auth.users(id),
    deleted_at timestamptz
);
CREATE INDEX telestrations_pull ON public.telestrations (team_id, profile_id, server_updated_at, sync_id);
CREATE TRIGGER telestrations_stamp BEFORE INSERT OR UPDATE ON public.telestrations
    FOR EACH ROW EXECUTE FUNCTION public.stamp_sync_row();
ALTER TABLE public.telestrations ENABLE ROW LEVEL SECURITY;
CREATE POLICY member_read ON public.telestrations FOR SELECT TO authenticated USING (public.is_team_member(team_id));
CREATE POLICY member_insert ON public.telestrations FOR INSERT TO authenticated WITH CHECK (public.is_team_member(team_id));
CREATE POLICY member_update ON public.telestrations FOR UPDATE TO authenticated
    USING (public.is_team_member(team_id)) WITH CHECK (public.is_team_member(team_id));
REVOKE ALL ON public.telestrations FROM anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON public.telestrations TO authenticated;

-- Voice over recordings and generated commentary. The audio stays in the team Drive
-- folder; rows carry its file ID. project_id carries projects.sync_id, video_id
-- videos.sync_id. voice_takes.id is the take's own id, distinct from the sync envelope UUID.
CREATE TABLE public.voice_takes (
    sync_id uuid PRIMARY KEY,
    team_id uuid NOT NULL REFERENCES public.teams(id),
    profile_id uuid NOT NULL,
    "id" text,
    "project_id" uuid,
    "video_id" uuid,
    "source_time" double precision,
    "reel_time" double precision,
    "duration" double precision,
    "audio_file" text,
    "language" text,
    "text" text,
    "words" text,
    "translations" text,
    "state" text,
    "created_at" text,
    "hold_offset" double precision,
    "occurrence" bigint,
    "drive_file_id" text,
    server_updated_at timestamptz NOT NULL,
    updated_by uuid NOT NULL REFERENCES auth.users(id),
    deleted_at timestamptz
);
CREATE INDEX voice_takes_pull ON public.voice_takes (team_id, profile_id, server_updated_at, sync_id);
CREATE TRIGGER voice_takes_stamp BEFORE INSERT OR UPDATE ON public.voice_takes
    FOR EACH ROW EXECUTE FUNCTION public.stamp_sync_row();
ALTER TABLE public.voice_takes ENABLE ROW LEVEL SECURITY;
CREATE POLICY member_read ON public.voice_takes FOR SELECT TO authenticated USING (public.is_team_member(team_id));
CREATE POLICY member_insert ON public.voice_takes FOR INSERT TO authenticated WITH CHECK (public.is_team_member(team_id));
CREATE POLICY member_update ON public.voice_takes FOR UPDATE TO authenticated
    USING (public.is_team_member(team_id)) WITH CHECK (public.is_team_member(team_id));
REVOKE ALL ON public.voice_takes FROM anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON public.voice_takes TO authenticated;

UPDATE public.schema_version SET version = 17 WHERE id = 1;

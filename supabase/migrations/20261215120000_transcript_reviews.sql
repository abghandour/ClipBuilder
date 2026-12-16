-- Per-language transcript reviews (docs/Talking-Head-Plan.md, phase 1). A row says one
-- language of one transcript set was marked reviewed while its text hashed to content_hash
-- (portable: times rounded to ms + text, never local row ids). video_id carries videos.sync_id.
-- Natural key: (video_id, transcription_key, language, is_translation).
-- Additive: older clients never touch this table. The schema version is NOT raised here:
-- released builds up to 1.177 (and stable 1.163) use the exact gate and stop syncing on a
-- version they do not know. Raise public.schema_version to 19 only when the release that
-- ships SyncSchemaGate (understood 19) goes out; min_client_version stays 15.

CREATE TABLE public.transcript_reviews (
    sync_id uuid PRIMARY KEY,
    team_id uuid NOT NULL REFERENCES public.teams(id),
    profile_id uuid NOT NULL,
    "video_id" uuid,
    "transcription_key" text,
    "language" text,
    "is_translation" bigint,
    "content_hash" text,
    "reviewed_at" double precision,
    "reviewed_by" text,
    server_updated_at timestamptz NOT NULL,
    updated_by uuid NOT NULL REFERENCES auth.users(id),
    deleted_at timestamptz
);
CREATE INDEX transcript_reviews_pull ON public.transcript_reviews (team_id, profile_id, server_updated_at, sync_id);
CREATE TRIGGER transcript_reviews_stamp BEFORE INSERT OR UPDATE ON public.transcript_reviews
    FOR EACH ROW EXECUTE FUNCTION public.stamp_sync_row();
ALTER TABLE public.transcript_reviews ENABLE ROW LEVEL SECURITY;
CREATE POLICY member_read ON public.transcript_reviews FOR SELECT TO authenticated USING (public.is_team_member(team_id));
CREATE POLICY member_insert ON public.transcript_reviews FOR INSERT TO authenticated WITH CHECK (public.is_team_member(team_id));
CREATE POLICY member_update ON public.transcript_reviews FOR UPDATE TO authenticated
    USING (public.is_team_member(team_id)) WITH CHECK (public.is_team_member(team_id));
REVOKE ALL ON public.transcript_reviews FROM anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON public.transcript_reviews TO authenticated;

-- At release: UPDATE public.schema_version SET version = 19 WHERE id = 1;

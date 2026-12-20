-- Invite email limits (docs/Team-Join-Plan.md, review round 2). Additive:
-- schema_version stays where it is.

-- The send-team-invite function claims an email before sending it: one
-- email per address every ten minutes across every team and invite row,
-- and 30 invite emails a day per sender. The claim stamps email_sent_at
-- first, so two requests at once cannot both send. Service role only.
CREATE OR REPLACE FUNCTION public.claim_invite_email(invite_id uuid, sender uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE invitation public.team_invites;
BEGIN
    SELECT i.* INTO invitation FROM public.team_invites i WHERE i.id = claim_invite_email.invite_id;
    IF invitation.id IS NULL THEN RETURN 'invalid'; END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('invite-email:' || lower(invitation.email), 0));
    IF EXISTS (SELECT 1 FROM public.team_invites i
               WHERE lower(i.email) = lower(invitation.email) AND i.email_sent_at > now() - interval '10 minutes') THEN
        RETURN 'recently_sent';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('invite-sender:' || claim_invite_email.sender::text, 0));
    IF (SELECT count(*) FROM public.team_invites i
        WHERE i.created_by = claim_invite_email.sender AND i.email_sent_at > now() - interval '1 day') >= 30 THEN
        RETURN 'daily_limit';
    END IF;
    UPDATE public.team_invites SET email_sent_at = now() WHERE id = invitation.id;
    RETURN 'claimed';
END;
$$;

-- A claimed email that could not be sent frees its claim.
CREATE OR REPLACE FUNCTION public.release_invite_email(invite_id uuid) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
    UPDATE public.team_invites SET email_sent_at = NULL WHERE id = release_invite_email.invite_id;
$$;

-- The legacy create goes through create_invite_v2: one open invite per
-- address, the strict address check, and the daily cap.
CREATE OR REPLACE FUNCTION public.create_invite(team_id uuid, email text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE created jsonb := public.create_invite_v2(create_invite.team_id, create_invite.email);
BEGIN
    IF created->>'code' IS NULL THEN RAISE EXCEPTION 'That address is already on the team'; END IF;
    RETURN (created->>'code')::uuid;
END;
$$;

REVOKE ALL ON FUNCTION public.claim_invite_email(uuid, uuid), public.release_invite_email(uuid)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_invite_email(uuid, uuid), public.release_invite_email(uuid) TO service_role;
REVOKE ALL ON FUNCTION public.create_invite(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_invite(uuid, text) TO authenticated;

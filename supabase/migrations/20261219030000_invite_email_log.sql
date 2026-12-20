-- Invite email log (docs/Team-Join-Plan.md, review round 3). Additive:
-- schema_version stays where it is. Each claimed invite email is a row, so
-- the per-address cooldown and the per-sender daily cap count real sends,
-- whoever made the invite and however often it was renewed.

CREATE TABLE IF NOT EXISTS public.invite_email_sends (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    invite_id uuid NOT NULL REFERENCES public.team_invites(id) ON DELETE CASCADE,
    sender_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    recipient text NOT NULL,
    sent_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS invite_email_sends_recipient ON public.invite_email_sends (recipient, sent_at);
CREATE INDEX IF NOT EXISTS invite_email_sends_sender ON public.invite_email_sends (sender_id, sent_at);
ALTER TABLE public.invite_email_sends ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.invite_email_sends FROM PUBLIC, anon, authenticated;

DROP FUNCTION IF EXISTS public.claim_invite_email(uuid, uuid);
DROP FUNCTION IF EXISTS public.release_invite_email(uuid);

-- Claims one email for an open invite: { status, send_id }. status is
-- claimed, invalid (gone, revoked, used or expired), recently_sent (this
-- address had one in the last ten minutes) or daily_limit (30 a day per sender).
CREATE FUNCTION public.claim_invite_email(invite_id uuid, sender uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE invitation public.team_invites; address text; send_id uuid;
BEGIN
    SELECT lower(i.email) INTO address FROM public.team_invites i WHERE i.id = claim_invite_email.invite_id;
    IF address IS NULL THEN RETURN jsonb_build_object('status', 'invalid'); END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('invite-email:' || address, 0));
    PERFORM pg_advisory_xact_lock(hashtextextended('invite-sender:' || claim_invite_email.sender::text, 0));
    SELECT i.* INTO invitation FROM public.team_invites i WHERE i.id = claim_invite_email.invite_id FOR UPDATE;
    IF invitation.id IS NULL OR invitation.revoked_at IS NOT NULL OR invitation.redeemed_at IS NOT NULL
       OR invitation.expires_at <= now() THEN
        RETURN jsonb_build_object('status', 'invalid');
    END IF;
    IF EXISTS (SELECT 1 FROM public.invite_email_sends s
               WHERE s.recipient = address AND s.sent_at > now() - interval '10 minutes') THEN
        RETURN jsonb_build_object('status', 'recently_sent');
    END IF;
    IF (SELECT count(*) FROM public.invite_email_sends s
        WHERE s.sender_id = claim_invite_email.sender AND s.sent_at > now() - interval '1 day') >= 30 THEN
        RETURN jsonb_build_object('status', 'daily_limit');
    END IF;
    INSERT INTO public.invite_email_sends(invite_id, sender_id, recipient)
        VALUES (invitation.id, claim_invite_email.sender, address) RETURNING id INTO send_id;
    UPDATE public.team_invites SET email_sent_at = now() WHERE id = invitation.id;
    RETURN jsonb_build_object('status', 'claimed', 'send_id', send_id);
END;
$$;

-- An email that could not be sent frees only its own claim; the invite's
-- email_sent_at goes back to its last real send.
CREATE FUNCTION public.release_invite_email(send_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE invite uuid;
BEGIN
    DELETE FROM public.invite_email_sends s WHERE s.id = release_invite_email.send_id RETURNING s.invite_id INTO invite;
    IF invite IS NULL THEN RETURN; END IF;
    UPDATE public.team_invites SET email_sent_at =
        (SELECT max(s.sent_at) FROM public.invite_email_sends s WHERE s.invite_id = invite)
        WHERE id = invite;
END;
$$;

REVOKE ALL ON FUNCTION public.claim_invite_email(uuid, uuid), public.release_invite_email(uuid)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_invite_email(uuid, uuid), public.release_invite_email(uuid) TO service_role;

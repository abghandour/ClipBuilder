-- Team join onboarding (docs/Team-Join-Plan.md). Additive only: no synced
-- table changes, so schema_version stays where it is. The old create_invite
-- and redeem_invite keep working for clients before the Join sheet.

ALTER TABLE public.team_invites
    ADD COLUMN IF NOT EXISTS created_at timestamptz NOT NULL DEFAULT now(),
    ADD COLUMN IF NOT EXISTS redeemed_at timestamptz,
    ADD COLUMN IF NOT EXISTS redeemed_by uuid REFERENCES auth.users(id),
    ADD COLUMN IF NOT EXISTS revoked_at timestamptz,
    ADD COLUMN IF NOT EXISTS email_sent_at timestamptz;

-- "m•••@example.com": enough for the invitee to recognise the address.
CREATE OR REPLACE FUNCTION public.mask_invite_email(email text) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
    SELECT CASE WHEN position('@' IN email) > 1
        THEN left(email, 1) || '•••' || substr(email, position('@' IN email))
        ELSE '•••' END;
$$;

-- Whether a user already belongs to the invite's team.
CREATE OR REPLACE FUNCTION public.invite_member_exists(team uuid, member uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT EXISTS (SELECT 1 FROM public.team_members m WHERE m.team_id = team AND m.user_id = member);
$$;

-- An invite's state before sign-in, from the link's code. Callable signed
-- out: the code is the secret, and only the team name and a masked email
-- come back.
CREATE OR REPLACE FUNCTION public.preview_invite(code uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE invitation public.team_invites; team_name text;
BEGIN
    SELECT i.* INTO invitation FROM public.team_invites i WHERE i.code = preview_invite.code;
    IF invitation.id IS NULL THEN RETURN jsonb_build_object('status', 'invalid'); END IF;
    SELECT t.name INTO team_name FROM public.teams t WHERE t.id = invitation.team_id;
    RETURN jsonb_build_object(
        'status', CASE
            WHEN invitation.revoked_at IS NOT NULL THEN 'revoked'
            WHEN invitation.redeemed_at IS NOT NULL THEN 'used'
            WHEN invitation.expires_at <= now() THEN 'expired'
            ELSE 'valid' END,
        'team_id', invitation.team_id,
        'team_name', team_name,
        'email_hint', public.mask_invite_email(invitation.email),
        'expires_at', invitation.expires_at);
END;
$$;

-- Redeems an invite and says why when it can't, instead of one exception.
-- A used invite is kept (redeemed_at), so "used" differs from a typo.
CREATE OR REPLACE FUNCTION public.redeem_invite_v2(code uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE invitation public.team_invites; member_email text; team_name text; outcome text;
BEGIN
    IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
    SELECT u.email INTO member_email FROM auth.users u
        WHERE u.id = auth.uid() AND u.email_confirmed_at IS NOT NULL;
    SELECT i.* INTO invitation FROM public.team_invites i WHERE i.code = redeem_invite_v2.code FOR UPDATE;
    IF invitation.id IS NULL THEN RETURN jsonb_build_object('status', 'invalid'); END IF;
    SELECT t.name INTO team_name FROM public.teams t WHERE t.id = invitation.team_id;
    IF public.invite_member_exists(invitation.team_id, auth.uid()) THEN
        outcome := 'already_member';
    ELSIF invitation.revoked_at IS NOT NULL THEN outcome := 'revoked';
    ELSIF invitation.redeemed_at IS NOT NULL THEN outcome := 'used';
    ELSIF invitation.expires_at <= now() THEN outcome := 'expired';
    ELSIF member_email IS NULL THEN outcome := 'unconfirmed';
    ELSIF lower(member_email) <> lower(invitation.email) THEN outcome := 'wrong_email';
    ELSE
        INSERT INTO public.team_members(team_id, user_id) VALUES (invitation.team_id, auth.uid())
            ON CONFLICT DO NOTHING;
        UPDATE public.team_invites SET redeemed_at = now(), redeemed_by = auth.uid()
            WHERE id = invitation.id;
        outcome := 'joined';
    END IF;
    RETURN jsonb_build_object(
        'status', outcome,
        'team_id', invitation.team_id,
        'team_name', team_name,
        'email_hint', public.mask_invite_email(invitation.email));
END;
$$;

-- Invites waiting for the signed-in user's confirmed address, so joining
-- needs no link or code.
CREATE OR REPLACE FUNCTION public.my_pending_invites()
RETURNS TABLE(code uuid, team_id uuid, team_name text, expires_at timestamptz, invited_by text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE member_email text;
BEGIN
    SELECT u.email INTO member_email FROM auth.users u
        WHERE u.id = auth.uid() AND u.email_confirmed_at IS NOT NULL;
    IF member_email IS NULL THEN RETURN; END IF;
    RETURN QUERY
        SELECT i.code, i.team_id, t.name, i.expires_at, inviter.email::text
        FROM public.team_invites i
        JOIN public.teams t ON t.id = i.team_id
        LEFT JOIN auth.users inviter ON inviter.id = i.created_by
        WHERE lower(i.email) = lower(member_email)
          AND i.redeemed_at IS NULL AND i.revoked_at IS NULL AND i.expires_at > now()
          AND NOT public.invite_member_exists(i.team_id, auth.uid())
        ORDER BY i.created_at DESC;
END;
$$;

-- Creates an invite, or renews the open one for the same address; tells a
-- member they are inviting someone already on the team. Any member may invite.
CREATE OR REPLACE FUNCTION public.create_invite_v2(team_id uuid, email text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE normalized text := lower(btrim(create_invite_v2.email)); invitation public.team_invites;
BEGIN
    IF NOT public.is_team_member(create_invite_v2.team_id) OR nullif(normalized, '') IS NULL
       OR position('@' IN normalized) < 2 THEN
        RAISE EXCEPTION 'Team membership and an email are required';
    END IF;
    IF EXISTS (SELECT 1 FROM public.team_members m JOIN auth.users u ON u.id = m.user_id
               WHERE m.team_id = create_invite_v2.team_id AND lower(u.email) = normalized) THEN
        RETURN jsonb_build_object('status', 'already_member', 'email', normalized);
    END IF;
    SELECT i.* INTO invitation FROM public.team_invites i
        WHERE i.team_id = create_invite_v2.team_id AND i.email = normalized
          AND i.redeemed_at IS NULL AND i.revoked_at IS NULL AND i.expires_at > now()
        ORDER BY i.created_at DESC LIMIT 1 FOR UPDATE;
    IF invitation.id IS NOT NULL THEN
        UPDATE public.team_invites SET expires_at = now() + interval '7 days'
            WHERE id = invitation.id RETURNING * INTO invitation;
        RETURN jsonb_build_object('status', 'renewed', 'id', invitation.id, 'code', invitation.code,
                                  'email', invitation.email, 'expires_at', invitation.expires_at);
    END IF;
    INSERT INTO public.team_invites(team_id, email) VALUES (create_invite_v2.team_id, normalized)
        RETURNING * INTO invitation;
    RETURN jsonb_build_object('status', 'created', 'id', invitation.id, 'code', invitation.code,
                              'email', invitation.email, 'expires_at', invitation.expires_at);
END;
$$;

-- Open invites of a team, for Settings › Team › Members.
CREATE OR REPLACE FUNCTION public.team_pending_invites(team_id uuid)
RETURNS TABLE(id uuid, email text, code uuid, created_at timestamptz, expires_at timestamptz, email_sent_at timestamptz)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    IF NOT public.is_team_member(team_pending_invites.team_id) THEN RAISE EXCEPTION 'Team membership required'; END IF;
    RETURN QUERY
        SELECT i.id, i.email, i.code, i.created_at, i.expires_at, i.email_sent_at
        FROM public.team_invites i
        WHERE i.team_id = team_pending_invites.team_id
          AND i.redeemed_at IS NULL AND i.revoked_at IS NULL AND i.expires_at > now()
        ORDER BY i.created_at DESC;
END;
$$;

CREATE OR REPLACE FUNCTION public.revoke_invite(id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE invitation public.team_invites;
BEGIN
    SELECT i.* INTO invitation FROM public.team_invites i WHERE i.id = revoke_invite.id FOR UPDATE;
    IF invitation.id IS NULL OR NOT public.is_team_member(invitation.team_id) THEN
        RAISE EXCEPTION 'Invite not found';
    END IF;
    UPDATE public.team_invites SET revoked_at = now() WHERE team_invites.id = invitation.id AND revoked_at IS NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.mask_invite_email(text), public.invite_member_exists(uuid, uuid),
    public.preview_invite(uuid), public.redeem_invite_v2(uuid), public.my_pending_invites(),
    public.create_invite_v2(uuid, text), public.team_pending_invites(uuid), public.revoke_invite(uuid)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.preview_invite(uuid) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.redeem_invite_v2(uuid), public.my_pending_invites(),
    public.create_invite_v2(uuid, text), public.team_pending_invites(uuid), public.revoke_invite(uuid)
    TO authenticated;

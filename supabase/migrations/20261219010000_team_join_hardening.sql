-- Team join hardening (docs/Team-Join-Plan.md, review round 1). Additive:
-- schema_version stays where it is.

-- One plain address: no lists, display names, quotes or whitespace, so an
-- invite email goes to exactly one recipient.
CREATE OR REPLACE FUNCTION public.valid_invite_email(email text) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
    SELECT email IS NOT NULL AND length(email) <= 254
       AND email ~ '^[^[:space:][:cntrl:]@,;:<>"''()\[\]\\]+@[^[:space:][:cntrl:]@,;:<>"''()\[\]\\]+\.[^[:space:][:cntrl:]@,;:<>"''()\[\]\\]+$';
$$;

-- The legacy redeem (clients before the Join sheet) honours revoked and
-- used invites and keeps the row, like redeem_invite_v2.
CREATE OR REPLACE FUNCTION public.redeem_invite(code uuid) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE invitation public.team_invites; member_email text;
BEGIN
    SELECT u.email INTO member_email FROM auth.users u
        WHERE u.id = auth.uid() AND u.email_confirmed_at IS NOT NULL;
    SELECT i.* INTO invitation FROM public.team_invites i
        WHERE i.code = redeem_invite.code FOR UPDATE;
    IF invitation.id IS NOT NULL AND public.invite_member_exists(invitation.team_id, auth.uid()) THEN
        RETURN invitation.team_id;
    END IF;
    IF invitation.id IS NULL OR invitation.expires_at <= now()
       OR invitation.revoked_at IS NOT NULL OR invitation.redeemed_at IS NOT NULL
       OR member_email IS NULL OR lower(member_email) <> lower(invitation.email) THEN
        RAISE EXCEPTION 'Invite is invalid, expired, or belongs to another email';
    END IF;
    INSERT INTO public.team_members(team_id, user_id) VALUES (invitation.team_id, auth.uid())
        ON CONFLICT DO NOTHING;
    UPDATE public.team_invites SET redeemed_at = now(), redeemed_by = auth.uid()
        WHERE id = invitation.id;
    RETURN invitation.team_id;
END;
$$;

-- The legacy create validates the address too.
CREATE OR REPLACE FUNCTION public.create_invite(team_id uuid, email text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE result uuid;
BEGIN
    IF NOT public.is_team_member(team_id) OR NOT public.valid_invite_email(lower(btrim(email))) THEN
        RAISE EXCEPTION 'Team membership and an email are required';
    END IF;
    INSERT INTO public.team_invites(team_id, email)
        VALUES (team_id, lower(btrim(email))) RETURNING code INTO result;
    RETURN result;
END;
$$;

-- One open invite per address and team, even when two teammates invite at
-- once; a strict address check.
CREATE OR REPLACE FUNCTION public.create_invite_v2(team_id uuid, email text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE normalized text := lower(btrim(create_invite_v2.email)); invitation public.team_invites;
BEGIN
    IF NOT public.is_team_member(create_invite_v2.team_id) THEN
        RAISE EXCEPTION 'Team membership required';
    END IF;
    IF NOT public.valid_invite_email(normalized) THEN
        RAISE EXCEPTION 'Enter one email address, like name@example.com';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended(create_invite_v2.team_id::text || ':' || normalized, 0));
    IF EXISTS (SELECT 1 FROM public.team_members m JOIN auth.users u ON u.id = m.user_id
               WHERE m.team_id = create_invite_v2.team_id AND lower(u.email) = normalized) THEN
        RETURN jsonb_build_object('status', 'already_member', 'email', normalized);
    END IF;
    SELECT i.* INTO invitation FROM public.team_invites i
        WHERE i.team_id = create_invite_v2.team_id AND lower(i.email) = normalized
          AND i.redeemed_at IS NULL AND i.revoked_at IS NULL AND i.expires_at > now()
        ORDER BY i.created_at DESC LIMIT 1 FOR UPDATE;
    IF invitation.id IS NOT NULL THEN
        UPDATE public.team_invites SET expires_at = now() + interval '7 days'
            WHERE id = invitation.id RETURNING * INTO invitation;
        RETURN jsonb_build_object('status', 'renewed', 'id', invitation.id, 'code', invitation.code,
                                  'email', invitation.email, 'expires_at', invitation.expires_at,
                                  'email_sent_at', invitation.email_sent_at);
    END IF;
    IF (SELECT count(*) FROM public.team_invites i
        WHERE i.created_by = auth.uid() AND i.created_at > now() - interval '1 day') >= 50 THEN
        RAISE EXCEPTION 'Too many invites today. Try again tomorrow.';
    END IF;
    INSERT INTO public.team_invites(team_id, email) VALUES (create_invite_v2.team_id, normalized)
        RETURNING * INTO invitation;
    RETURN jsonb_build_object('status', 'created', 'id', invitation.id, 'code', invitation.code,
                              'email', invitation.email, 'expires_at', invitation.expires_at,
                              'email_sent_at', invitation.email_sent_at);
END;
$$;

-- Revoking an invite that was already used says so instead of stamping it.
CREATE OR REPLACE FUNCTION public.revoke_invite(id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE invitation public.team_invites;
BEGIN
    SELECT i.* INTO invitation FROM public.team_invites i WHERE i.id = revoke_invite.id FOR UPDATE;
    IF invitation.id IS NULL OR NOT public.is_team_member(invitation.team_id) THEN
        RAISE EXCEPTION 'Invite not found';
    END IF;
    IF invitation.redeemed_at IS NOT NULL THEN
        RAISE EXCEPTION 'This invite was already used: they are on the team.';
    END IF;
    UPDATE public.team_invites SET revoked_at = now()
        WHERE team_invites.id = invitation.id AND revoked_at IS NULL AND redeemed_at IS NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.valid_invite_email(text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.create_invite_v2(uuid, text), public.revoke_invite(uuid),
    public.redeem_invite(uuid), public.create_invite(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_invite_v2(uuid, text), public.revoke_invite(uuid),
    public.redeem_invite(uuid), public.create_invite(uuid, text) TO authenticated;

-- A team name shows in invite emails and the join page: one short line.
CREATE OR REPLACE FUNCTION public.create_team(name text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE result uuid;
BEGIN
    IF auth.uid() IS NULL OR nullif(btrim(name), '') IS NULL THEN
        RAISE EXCEPTION 'Sign in and provide a team name';
    END IF;
    IF length(btrim(name)) > 60 OR btrim(name) ~ '[[:cntrl:]]' THEN
        RAISE EXCEPTION 'Use a team name of up to 60 characters on one line';
    END IF;
    INSERT INTO public.teams(name) VALUES (btrim(name)) RETURNING id INTO result;
    INSERT INTO public.team_members(team_id, user_id, role) VALUES (result, auth.uid(), 'owner');
    RETURN result;
END;
$$;

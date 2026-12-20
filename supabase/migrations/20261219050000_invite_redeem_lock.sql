-- Invite redemption and creation take one lock per team and address
-- (docs/Team-Join-Plan.md, review round 5), so an invite made while its
-- address joins is never left open. Additive: schema_version stays.

CREATE OR REPLACE FUNCTION public.redeem_invite_v2(code uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE invitation public.team_invites; member_email text; team_name text; outcome text;
BEGIN
    IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
    SELECT u.email INTO member_email FROM auth.users u
        WHERE u.id = auth.uid() AND u.email_confirmed_at IS NOT NULL;
    -- The lock create_invite_v2 takes for this team and address, before the
    -- row lock: an invite made while this joins sees the new member.
    SELECT i.* INTO invitation FROM public.team_invites i WHERE i.code = redeem_invite_v2.code;
    IF invitation.id IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock(hashtextextended(invitation.team_id::text || ':' || lower(invitation.email), 0));
    END IF;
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

CREATE OR REPLACE FUNCTION public.redeem_invite(code uuid) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE invitation public.team_invites; member_email text;
BEGIN
    SELECT u.email INTO member_email FROM auth.users u
        WHERE u.id = auth.uid() AND u.email_confirmed_at IS NOT NULL;
    SELECT i.* INTO invitation FROM public.team_invites i WHERE i.code = redeem_invite.code;
    IF invitation.id IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock(hashtextextended(invitation.team_id::text || ':' || lower(invitation.email), 0));
    END IF;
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
    -- A redemption that finished while this waited for the row lock.
    IF EXISTS (SELECT 1 FROM public.team_members m JOIN auth.users u ON u.id = m.user_id
               WHERE m.team_id = create_invite_v2.team_id AND lower(u.email) = normalized) THEN
        RETURN jsonb_build_object('status', 'already_member', 'email', normalized);
    END IF;
    -- One sender's invites are counted one at a time, so calls at once can't all pass.
    PERFORM pg_advisory_xact_lock(hashtextextended('invite-create-sender:' || auth.uid()::text, 0));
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

REVOKE ALL ON FUNCTION public.redeem_invite_v2(uuid), public.redeem_invite(uuid), public.create_invite_v2(uuid, text)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.redeem_invite_v2(uuid), public.redeem_invite(uuid), public.create_invite_v2(uuid, text)
    TO authenticated;

-- Team keys, review round 1 (docs/Team-Keys-Plan.md). Additive:
-- schema_version stays. Two overlapping calls could disagree:
--   * replacing a key while it stops being shared: both now take one lock;
--   * inviting while being removed: the inviter's membership row is locked,
--     so the invite is revoked with them or refused.

CREATE OR REPLACE FUNCTION public.delete_team_service_key(team_id uuid, profile_id uuid, service text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    IF NOT public.is_team_owner(delete_team_service_key.team_id) THEN
        RAISE EXCEPTION 'Only the team owner can stop sharing a key';
    END IF;
    IF delete_team_service_key.profile_id IS NULL OR delete_team_service_key.service IS NULL THEN
        RAISE EXCEPTION 'Unknown service';
    END IF;
    -- The same lock as set_team_service_key.
    PERFORM pg_advisory_xact_lock(hashtextextended('team_service_key:' || delete_team_service_key.team_id::text
        || ':' || delete_team_service_key.profile_id::text || ':' || delete_team_service_key.service, 0));
    DELETE FROM public.team_service_keys k
        WHERE k.team_id = delete_team_service_key.team_id AND k.profile_id = delete_team_service_key.profile_id
          AND k.service = delete_team_service_key.service;
END;
$$;

-- Holds the caller's membership until the transaction ends: a removal
-- waits for it, or this waits for the removal and finds no row.
CREATE FUNCTION public.hold_team_membership(wanted_team uuid) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    PERFORM 1 FROM public.team_members m
        WHERE m.team_id = wanted_team AND m.user_id = auth.uid() FOR KEY SHARE;
    RETURN FOUND;
END;
$$;
REVOKE ALL ON FUNCTION public.hold_team_membership(uuid) FROM PUBLIC, anon, authenticated, service_role;

-- As before, with the membership held (create_invite goes through it).
CREATE OR REPLACE FUNCTION public.create_invite_v2(team_id uuid, email text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE normalized text := lower(btrim(create_invite_v2.email)); invitation public.team_invites;
BEGIN
    IF NOT public.hold_team_membership(create_invite_v2.team_id) THEN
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

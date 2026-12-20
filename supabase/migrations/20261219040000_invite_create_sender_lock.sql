-- Invite creation cap under concurrency (docs/Team-Join-Plan.md, review
-- round 4). Additive: schema_version stays where it is.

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

REVOKE ALL ON FUNCTION public.create_invite_v2(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_invite_v2(uuid, text) TO authenticated;

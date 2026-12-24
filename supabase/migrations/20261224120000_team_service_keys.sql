-- Shared service keys and removing members (docs/Team-Keys-Plan.md).
-- Additive: released clients call none of this and schema_version stays.
--
-- A key's text lives only in Supabase Vault (encrypted at rest). This table
-- links a team profile and service to its Vault secret; clients have no
-- grant on it and reach it only through the functions below.

CREATE EXTENSION IF NOT EXISTS supabase_vault WITH SCHEMA vault;

CREATE TABLE public.team_service_keys (
    team_id uuid NOT NULL REFERENCES public.teams(id) ON DELETE CASCADE,
    profile_id uuid NOT NULL,
    service text NOT NULL CHECK (service IN ('elevenlabs', 'synclabs')),
    secret_id uuid NOT NULL UNIQUE,
    -- New on every change: a Mac fetches the key again only when it differs.
    revision uuid NOT NULL DEFAULT gen_random_uuid(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    updated_by uuid,
    PRIMARY KEY (team_id, profile_id, service)
);
ALTER TABLE public.team_service_keys ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.team_service_keys FROM PUBLIC, anon, authenticated;

-- A link that goes takes its Vault secret with it, also by cascade.
CREATE FUNCTION public.drop_team_service_secret() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    DELETE FROM vault.secrets WHERE id = OLD.secret_id;
    RETURN OLD;
END;
$$;
CREATE TRIGGER team_service_keys_drop_secret AFTER DELETE ON public.team_service_keys
    FOR EACH ROW EXECUTE FUNCTION public.drop_team_service_secret();

CREATE FUNCTION public.is_team_owner(wanted_team uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT EXISTS (SELECT 1 FROM public.team_members m
                   WHERE m.team_id = wanted_team AND m.user_id = auth.uid() AND m.role = 'owner');
$$;

-- Which services have a shared key, never the key. Someone who is not on
-- the team gets member = false rather than an error, so a removed member's
-- app can tell that from a failure.
CREATE FUNCTION public.team_service_key_status(team_id uuid, profile_id uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE caller_role text;
BEGIN
    IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
    SELECT m.role INTO caller_role FROM public.team_members m
        WHERE m.team_id = team_service_key_status.team_id AND m.user_id = auth.uid();
    IF caller_role IS NULL THEN RETURN jsonb_build_object('member', false, 'keys', '[]'::jsonb); END IF;
    RETURN jsonb_build_object('member', true, 'role', caller_role, 'keys', (
        SELECT coalesce(jsonb_agg(jsonb_build_object('service', k.service, 'revision', k.revision)
                                  ORDER BY k.service), '[]'::jsonb)
          FROM public.team_service_keys k
         WHERE k.team_id = team_service_key_status.team_id
           AND k.profile_id = team_service_key_status.profile_id));
END;
$$;

CREATE FUNCTION public.team_service_key(team_id uuid, profile_id uuid, service text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE result jsonb;
BEGIN
    IF NOT public.is_team_member(team_service_key.team_id) THEN RAISE EXCEPTION 'Team membership required'; END IF;
    SELECT jsonb_build_object('key', s.decrypted_secret, 'revision', k.revision) INTO result
      FROM public.team_service_keys k JOIN vault.decrypted_secrets s ON s.id = k.secret_id
     WHERE k.team_id = team_service_key.team_id AND k.profile_id = team_service_key.profile_id
       AND k.service = team_service_key.service;
    RETURN result;
END;
$$;

-- Returns the new revision. No message here ever quotes the key.
CREATE FUNCTION public.set_team_service_key(team_id uuid, profile_id uuid, service text, secret text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE existing uuid; created uuid; result uuid := gen_random_uuid();
BEGIN
    IF NOT public.is_team_owner(set_team_service_key.team_id) THEN
        RAISE EXCEPTION 'Only the team owner can share a key';
    END IF;
    IF set_team_service_key.service IS NULL OR set_team_service_key.service NOT IN ('elevenlabs', 'synclabs') THEN
        RAISE EXCEPTION 'Unknown service';
    END IF;
    IF set_team_service_key.secret IS NULL OR length(set_team_service_key.secret) NOT BETWEEN 8 AND 512
       OR set_team_service_key.secret ~ '[[:space:][:cntrl:]]' THEN
        RAISE EXCEPTION 'That does not look like an API key';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.profile_documents d
                   WHERE d.team_id = set_team_service_key.team_id
                     AND d.profile_id = set_team_service_key.profile_id AND d.deleted_at IS NULL) THEN
        RAISE EXCEPTION 'Sync this profile with the team first';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('team_service_key:' || set_team_service_key.team_id::text
        || ':' || set_team_service_key.profile_id::text || ':' || set_team_service_key.service, 0));
    SELECT k.secret_id INTO existing FROM public.team_service_keys k
        WHERE k.team_id = set_team_service_key.team_id AND k.profile_id = set_team_service_key.profile_id
          AND k.service = set_team_service_key.service;
    IF existing IS NOT NULL THEN
        PERFORM vault.update_secret(existing, set_team_service_key.secret);
        UPDATE public.team_service_keys k SET revision = result, updated_at = now(), updated_by = auth.uid()
            WHERE k.secret_id = existing;
    ELSE
        created := vault.create_secret(set_team_service_key.secret, 'clipbuilder:' || gen_random_uuid()::text,
                                       'Clip Builder shared service key');
        INSERT INTO public.team_service_keys(team_id, profile_id, service, secret_id, revision, updated_by)
            VALUES (set_team_service_key.team_id, set_team_service_key.profile_id, set_team_service_key.service,
                    created, result, auth.uid());
    END IF;
    RETURN result;
END;
$$;

CREATE FUNCTION public.delete_team_service_key(team_id uuid, profile_id uuid, service text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    IF NOT public.is_team_owner(delete_team_service_key.team_id) THEN
        RAISE EXCEPTION 'Only the team owner can stop sharing a key';
    END IF;
    DELETE FROM public.team_service_keys k
        WHERE k.team_id = delete_team_service_key.team_id AND k.profile_id = delete_team_service_key.profile_id
          AND k.service = delete_team_service_key.service;
END;
$$;

-- The owner removes a member. Every read and write checks membership live,
-- so access ends at once. Invites go first: one being redeemed right now
-- holds its row, so the DELETE after it sees the member it made.
CREATE FUNCTION public.remove_team_member(team_id uuid, user_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE target_role text; target_email text;
BEGIN
    IF NOT public.is_team_owner(remove_team_member.team_id) THEN
        RAISE EXCEPTION 'Only the team owner can remove someone';
    END IF;
    IF remove_team_member.user_id = auth.uid() THEN RAISE EXCEPTION 'The owner cannot be removed'; END IF;
    SELECT m.role INTO target_role FROM public.team_members m
        WHERE m.team_id = remove_team_member.team_id AND m.user_id = remove_team_member.user_id FOR UPDATE;
    IF target_role IS NULL THEN RETURN jsonb_build_object('status', 'not_member'); END IF;
    IF target_role = 'owner' THEN RAISE EXCEPTION 'The owner cannot be removed'; END IF;
    SELECT lower(u.email) INTO target_email FROM auth.users u WHERE u.id = remove_team_member.user_id;
    UPDATE public.team_invites i SET revoked_at = now()
        WHERE i.team_id = remove_team_member.team_id AND i.redeemed_at IS NULL AND i.revoked_at IS NULL
          AND (lower(i.email) = target_email OR i.created_by = remove_team_member.user_id);
    DELETE FROM public.team_members m
        WHERE m.team_id = remove_team_member.team_id AND m.user_id = remove_team_member.user_id;
    RETURN jsonb_build_object('status', 'removed');
END;
$$;

REVOKE ALL ON FUNCTION public.drop_team_service_secret(), public.is_team_owner(uuid),
    public.team_service_key_status(uuid, uuid), public.team_service_key(uuid, uuid, text),
    public.set_team_service_key(uuid, uuid, text, text), public.delete_team_service_key(uuid, uuid, text),
    public.remove_team_member(uuid, uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.team_service_key_status(uuid, uuid), public.team_service_key(uuid, uuid, text),
    public.set_team_service_key(uuid, uuid, text, text), public.delete_team_service_key(uuid, uuid, text),
    public.remove_team_member(uuid, uuid) TO authenticated;

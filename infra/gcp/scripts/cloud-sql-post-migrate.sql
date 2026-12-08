-- =============================================================================
-- CLOUD SQL POST-MIGRATION GRANTS
-- =============================================================================
-- Schema and table creation belongs exclusively to the baseline and ordered
-- migrations. This final step only grants the application role access.

-- Reclaim checkpoint tables before the schema-wide grants below.
DO $$
DECLARE
  added_runtime_membership boolean := false;
BEGIN
  -- Earlier releases handed the checkpoint tables to the app. A PostgreSQL
  -- 15 migrator with CREATEROLE can acquire the old owner's rights for this
  -- transaction and discard that membership immediately after transfer.
  IF NOT pg_has_role(current_user, 'orchestrator_app', 'USAGE') AND EXISTS (
    SELECT 1 FROM pg_class
    WHERE oid IN ('public.checkpoint_migrations'::regclass, 'public.checkpoints'::regclass,
                  'public.checkpoint_blobs'::regclass, 'public.checkpoint_writes'::regclass)
      AND relowner = 'orchestrator_app'::regrole
  ) THEN
    EXECUTE format('GRANT orchestrator_app TO %I', current_user);
    added_runtime_membership := true;
  END IF;
  ALTER TABLE public.checkpoint_migrations OWNER TO CURRENT_USER;
  ALTER TABLE public.checkpoints OWNER TO CURRENT_USER;
  ALTER TABLE public.checkpoint_blobs OWNER TO CURRENT_USER;
  ALTER TABLE public.checkpoint_writes OWNER TO CURRENT_USER;
  IF added_runtime_membership THEN
    EXECUTE format('REVOKE orchestrator_app FROM %I', current_user);
  END IF;
END
$$;

DO $$
DECLARE
  schema_name_value TEXT;
BEGIN
  FOR schema_name_value IN
    SELECT schema_name
    FROM information_schema.schemata
    WHERE schema_name NOT IN (
      'information_schema',
      'pg_catalog',
      'pg_toast',
      'authz',
      'orchestrator_deploy'
    )
  LOOP
    EXECUTE format(
      'GRANT USAGE ON SCHEMA %I TO orchestrator_app',
      schema_name_value
    );
    EXECUTE format(
      'GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA %I TO orchestrator_app',
      schema_name_value
    );
    EXECUTE format(
      'GRANT USAGE, SELECT, UPDATE ON ALL SEQUENCES IN SCHEMA %I TO orchestrator_app',
      schema_name_value
    );
    EXECUTE format(
      'GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA %I TO orchestrator_app',
      schema_name_value
    );
    EXECUTE format(
      'ALTER DEFAULT PRIVILEGES IN SCHEMA %I GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO orchestrator_app',
      schema_name_value
    );
    EXECUTE format(
      'ALTER DEFAULT PRIVILEGES IN SCHEMA %I GRANT USAGE, SELECT, UPDATE ON SEQUENCES TO orchestrator_app',
      schema_name_value
    );
    EXECUTE format(
      'ALTER DEFAULT PRIVILEGES IN SCHEMA %I GRANT EXECUTE ON FUNCTIONS TO orchestrator_app',
      schema_name_value
    );
  END LOOP;
END
$$;

-- A built-in Cloud SQL user may start with database administration privileges.
-- Keep the legacy service-role memberships used by other schemas, while
-- limiting authz and the migration ledger to their explicitly granted roles.
ALTER ROLE orchestrator_app NOCREATEROLE NOCREATEDB;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_roles
    WHERE rolname = 'cloudsqlsuperuser' AND pg_has_role('orchestrator_app', oid, 'MEMBER')
  ) THEN
    REVOKE cloudsqlsuperuser FROM orchestrator_app;
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_roles
    WHERE (rolsuper OR rolbypassrls OR rolcreaterole OR rolcreatedb
      OR rolname IN ('cloudsqlsuperuser', 'pg_read_all_data', 'pg_write_all_data'))
      AND pg_has_role('orchestrator_app', oid, 'MEMBER')
  ) THEN
    RAISE EXCEPTION 'The application login must not inherit unrestricted database access';
  END IF;
END
$$;

REVOKE ALL ON SCHEMA orchestrator_deploy FROM orchestrator_app;
REVOKE ALL ON ALL TABLES IN SCHEMA orchestrator_deploy FROM orchestrator_app;
ALTER DEFAULT PRIVILEGES IN SCHEMA orchestrator_deploy REVOKE ALL ON TABLES FROM orchestrator_app;

REVOKE ALL ON SCHEMA authz FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON ALL TABLES IN SCHEMA authz FROM PUBLIC, anon, authenticated, service_role, orchestrator_app;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA authz FROM PUBLIC, anon, authenticated, service_role, orchestrator_app;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA authz FROM PUBLIC, anon, authenticated, service_role, orchestrator_app;
ALTER DEFAULT PRIVILEGES IN SCHEMA authz
  REVOKE ALL ON TABLES FROM anon, authenticated, service_role, orchestrator_app;
ALTER DEFAULT PRIVILEGES IN SCHEMA authz
  REVOKE ALL ON SEQUENCES FROM anon, authenticated, service_role, orchestrator_app;
ALTER DEFAULT PRIVILEGES IN SCHEMA authz
  REVOKE EXECUTE ON FUNCTIONS FROM anon, authenticated, service_role, orchestrator_app;
GRANT USAGE ON SCHEMA authz TO orchestrator_app;
GRANT EXECUTE ON FUNCTION
  authz.rbac_get_organization_users(varchar),
  authz.rbac_get_user_organizations(uuid),
  authz.rbac_get_user_permissions(uuid, varchar),
  authz.rbac_get_user_roles(uuid, varchar),
  authz.rbac_has_permission(uuid, varchar, varchar, varchar, uuid)
TO orchestrator_app;

-- This is the trusted API database login. The API checks organization access
-- through RBAC before serving tenant data. Match the identity/profile calls
-- and the existing guarded RBAC and entitlement operations, command by command.
DO $$
DECLARE
  allowed record;
  command text;
  policy_name text;
BEGIN
  FOR allowed IN
    SELECT * FROM (VALUES
      ('users', ARRAY['SELECT', 'INSERT']),
      ('auth_identity_links', ARRAY['SELECT', 'INSERT', 'UPDATE']),
      ('rbac_roles', ARRAY['SELECT']),
      ('rbac_permissions', ARRAY['SELECT']),
      ('rbac_user_org_roles', ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE']),
      ('rbac_role_permissions', ARRAY['SELECT', 'INSERT', 'DELETE']),
      ('rbac_audit_log', ARRAY['SELECT', 'INSERT']),
      ('org_entitlements', ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE'])
    ) AS access(table_name, commands)
  LOOP
    EXECUTE format('ALTER TABLE authz.%I ENABLE ROW LEVEL SECURITY', allowed.table_name);
    FOREACH command IN ARRAY allowed.commands LOOP
      policy_name := 'orchestrator_app_' || lower(command);
      EXECUTE format('GRANT %s ON authz.%I TO orchestrator_app', command, allowed.table_name);
      EXECUTE format('DROP POLICY IF EXISTS %I ON authz.%I', policy_name, allowed.table_name);
      EXECUTE format(
        'CREATE POLICY %I ON authz.%I FOR %s TO orchestrator_app %s',
        policy_name, allowed.table_name, command,
        CASE command
          WHEN 'INSERT' THEN 'WITH CHECK (true)'
          WHEN 'UPDATE' THEN 'USING (true) WITH CHECK (true)'
          ELSE 'USING (true)'
        END
      );
    END LOOP;
  END LOOP;
END
$$;

-- PostgresSaver.setup() in the pinned SDK runs CREATE SCHEMA IF NOT EXISTS
-- even when its schema already exists. Keep database CREATE for that step.
-- The migrator prepares the checkpoint tables below; the app needs neither
-- temporary objects nor the ability to create objects in public.
REVOKE ALL ON DATABASE orchestrator_ai FROM orchestrator_app;
GRANT CONNECT, CREATE ON DATABASE orchestrator_ai TO orchestrator_app;
REVOKE TEMPORARY ON DATABASE orchestrator_ai FROM PUBLIC, anon, authenticated, service_role;
GRANT TEMPORARY ON DATABASE orchestrator_ai TO CURRENT_USER;
REVOKE CREATE ON SCHEMA public FROM PUBLIC, anon, authenticated, service_role, orchestrator_app;
GRANT CREATE ON SCHEMA public TO CURRENT_USER;

-- The API does not call these legacy owner-privileged helpers. Remove the
-- generic schema-wide grant above as well as any inherited EXECUTE.
REVOKE EXECUTE ON FUNCTION
  public.cleanup_expired_pii_mappings(),
  public.decrypt_pii_value(bytea),
  public.delete_user_pii_data(uuid),
  public.encrypt_pii_value(text),
  public.extend_pii_expiration(uuid, integer)
FROM PUBLIC, anon, authenticated, service_role, orchestrator_app;

-- @langchain/langgraph-checkpoint-postgres 1.0.4 has migrations 0 through 4.
-- The Cloud SQL baseline defines the four tables (0–3); version 4 makes the
-- checkpoint blob nullable. Record the known versions before the runtime
-- calls setup(), which then only reads the version ledger.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.checkpoint_migrations WHERE v NOT BETWEEN 0 AND 4) THEN
    RAISE EXCEPTION 'Unexpected LangGraph checkpoint migration version';
  END IF;
END
$$;
ALTER TABLE public.checkpoint_blobs ALTER COLUMN blob DROP NOT NULL;
INSERT INTO public.checkpoint_migrations (v) SELECT generate_series(0, 4)
ON CONFLICT (v) DO NOTHING;
REVOKE ALL ON public.checkpoint_migrations FROM PUBLIC, anon, authenticated, service_role, orchestrator_app;
GRANT SELECT ON public.checkpoint_migrations TO orchestrator_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.checkpoints, public.checkpoint_blobs, public.checkpoint_writes
TO orchestrator_app;

DROP POLICY IF EXISTS orchestrator_app_checkpoint_versions ON public.checkpoint_migrations;
CREATE POLICY orchestrator_app_checkpoint_versions ON public.checkpoint_migrations
FOR SELECT TO orchestrator_app USING (true);

DO $$
DECLARE
  checkpoint_table text;
BEGIN
  FOREACH checkpoint_table IN ARRAY ARRAY['checkpoints', 'checkpoint_blobs', 'checkpoint_writes'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS orchestrator_app_checkpoint_data ON public.%I', checkpoint_table);
    EXECUTE format(
      'CREATE POLICY orchestrator_app_checkpoint_data ON public.%I TO orchestrator_app USING (true) WITH CHECK (true)',
      checkpoint_table
    );
  END LOOP;
END
$$;

-- Application functions (rbac_*, etc.) reference tables in sibling schemas
-- (authz, marketing, …) without schema qualification, relying on search_path.
-- The app role otherwise defaults to just 'public', so those functions fail at
-- runtime (e.g. "relation \"rbac_user_org_roles\" does not exist"). Give the app
-- role a search_path spanning every application schema.
DO $$
DECLARE
  schema_list TEXT;
BEGIN
  SELECT string_agg(quote_ident(nspname), ', ' ORDER BY (nspname <> 'public'), nspname)
  INTO schema_list
  FROM pg_namespace
  WHERE nspname NOT LIKE 'pg_%'
    AND nspname NOT IN ('information_schema', 'orchestrator_deploy');
  EXECUTE format('ALTER ROLE orchestrator_app SET search_path = %s', schema_list);
END
$$;

DO $$
BEGIN
  IF has_database_privilege('orchestrator_app', current_database(), 'TEMPORARY')
    OR has_schema_privilege('orchestrator_app', 'public', 'CREATE')
  THEN
    RAISE EXCEPTION 'The application login retains unneeded CREATE or TEMP privileges';
  END IF;
  IF NOT has_schema_privilege('orchestrator_app', 'public', 'USAGE') THEN
    RAISE EXCEPTION 'orchestrator_app is missing USAGE on public schema';
  END IF;
  IF NOT has_table_privilege(
    'orchestrator_app',
    'public.agents',
    'SELECT'
  ) THEN
    RAISE EXCEPTION 'orchestrator_app is missing SELECT on public.agents';
  END IF;
END
$$;

-- The seeded Marketing Swarm model configs assume the local/multi-provider
-- profile (Ollama models, provider 'xai', 'claude-sonnet-4-6') and do not
-- resolve through OpenRouter, so the swarm cannot run on this profile.
-- Normalize them to valid OpenRouter model ids inside the allow-list. Idempotent
-- and guarded so it is a no-op where the marketing schema is not present.
DO $$
BEGIN
  IF to_regclass('marketing.agent_llm_configs') IS NULL THEN
    RETURN;
  END IF;

  -- xAI: correct the provider slug and pick a current, valid Grok.
  UPDATE marketing.agent_llm_configs
    SET llm_provider = 'x-ai', llm_model = 'grok-4.5',
        display_name = 'Grok 4.5', is_local = false
    WHERE llm_provider = 'xai';

  -- Anthropic: 'claude-sonnet-4-6' is not an OpenRouter id.
  UPDATE marketing.agent_llm_configs
    SET llm_model = 'claude-sonnet-5', display_name = 'Claude Sonnet 5'
    WHERE llm_provider = 'anthropic' AND llm_model = 'claude-sonnet-4-6';

  -- '-google' variant agents were mislabeled (openai/gpt-4o) — use a real Google model.
  UPDATE marketing.agent_llm_configs
    SET llm_provider = 'google', llm_model = 'gemini-2.5-flash',
        display_name = 'Gemini 2.5 Flash', is_local = false
    WHERE agent_slug LIKE '%-google' AND llm_provider = 'openai';

  -- '-ollama' variant agents -> DeepSeek (a ZDR-capable model; the client
  -- enforces zero-data-retention and OpenAI has no ZDR endpoint on OpenRouter).
  UPDATE marketing.agent_llm_configs
    SET llm_provider = 'deepseek', llm_model = 'deepseek-chat-v3.1',
        display_name = 'DeepSeek V3.1', is_local = false
    WHERE agent_slug LIKE '%-ollama' AND llm_provider = 'ollama';

  -- Any remaining OpenAI configs cannot satisfy the ZDR policy -> DeepSeek.
  UPDATE marketing.agent_llm_configs
    SET llm_provider = 'deepseek', llm_model = 'deepseek-chat-v3.1',
        display_name = 'DeepSeek V3.1', is_local = false
    WHERE llm_provider = 'openai';

  -- Remove all remaining local (Ollama) configs — non-functional on OpenRouter.
  DELETE FROM marketing.agent_llm_configs WHERE llm_provider = 'ollama';

  -- Any agent left without a config gets a default (ZDR-capable) model.
  INSERT INTO marketing.agent_llm_configs
    (id, agent_slug, llm_provider, llm_model, display_name, is_default, created_at, is_local)
  SELECT gen_random_uuid(), a.slug, 'deepseek', 'deepseek-chat-v3.1', 'DeepSeek V3.1', true, now(), false
  FROM marketing.agents a
  WHERE NOT EXISTS (
    SELECT 1 FROM marketing.agent_llm_configs c WHERE c.agent_slug = a.slug
  );

  -- Ensure each agent still has exactly one default.
  WITH need AS (
    SELECT agent_slug FROM marketing.agent_llm_configs
    GROUP BY agent_slug HAVING NOT bool_or(is_default)
  ),
  pick AS (
    SELECT DISTINCT ON (agent_slug) id FROM marketing.agent_llm_configs
    WHERE agent_slug IN (SELECT agent_slug FROM need)
    ORDER BY agent_slug, created_at
  )
  UPDATE marketing.agent_llm_configs SET is_default = true
    WHERE id IN (SELECT id FROM pick);
END
$$;

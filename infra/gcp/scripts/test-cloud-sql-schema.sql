BEGIN;

DO $$
DECLARE
  system_id constant uuid := '00000000-0000-0000-0000-000000000000';
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM auth.users a JOIN authz.users u USING (id)
    WHERE a.id = system_id AND u.status = 'active'
  ) OR EXISTS (
    SELECT 1 FROM authz.auth_identity_links WHERE user_id = system_id
  ) THEN
    RAISE EXCEPTION 'Expected a system identity for foreign keys, without a login link';
  END IF;

  IF EXISTS (
    SELECT 1 FROM auth.users WHERE id <> system_id
  ) OR EXISTS (
    SELECT 1 FROM authz.users WHERE id <> system_id
  ) OR to_regclass('auth.identities') IS NOT NULL
    OR to_regnamespace('storage') IS NOT NULL
    OR EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime')
  THEN
    RAISE EXCEPTION 'The Cloud SQL profile must not install Supabase personas or provider services';
  END IF;

  IF to_regclass('ambient.storage_watches') IS NULL
    OR to_regclass('hr.new_hires') IS NULL
    OR to_regclass('hr.onboarding_tasks') IS NULL
    OR to_regclass('ambient.database_change_events') IS NULL
    OR (SELECT count(*) FROM ambient.triggers
        WHERE created_by = system_id AND (org_slug, name) IN (
          ('human-resources', 'New hire onboarding'),
          ('marketing', 'Weekly competitor watch'),
          ('corporate', 'Weekly exec digest')
        )) <> 3
  THEN
    RAISE EXCEPTION 'Portable workflow tables and triggers were not preserved';
  END IF;

  IF (SELECT count(*) FROM public.agents
      WHERE slug IN ('send-invoice', 'request-submittal-review') AND agent_type = 'a2a') <> 2
    OR NOT EXISTS (
      SELECT 1 FROM ambient.triggers WHERE org_slug = 'finance' AND name = 'Invoice sent by a partner'
    ) OR EXISTS (
      SELECT 1 FROM ambient.triggers WHERE org_slug = 'finance' AND name = 'Invoice dropped in intake'
    ) OR EXISTS (
      SELECT 1 FROM ambient.storage_watches WHERE org_slug = 'finance' AND bucket = 'intake'
    )
  THEN
    RAISE EXCEPTION 'Expected the portable A2A examples without the Supabase Storage example';
  END IF;

  IF has_table_privilege('anon', 'public.agents', 'SELECT')
    OR has_table_privilege('authenticated', 'authz.users', 'SELECT')
    OR NOT has_table_privilege('orchestrator_app', 'public.agents', 'SELECT')
    OR EXISTS (
      SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname IN ('public', 'authz') AND c.relkind IN ('r', 'p') AND NOT c.relrowsecurity
    )
  THEN
    RAISE EXCEPTION 'Cloud SQL migration did not preserve platform RLS or app-role access';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.agents
    WHERE slug = 'video-generator' AND agent_type = 'media' AND status = 'disabled'
      AND metadata->>'hidden' = 'true' AND metadata->>'status' = 'disabled'
  ) OR NOT EXISTS (SELECT 1 FROM public.agents WHERE status = 'active')
  THEN
    RAISE EXCEPTION 'Expected active agents and a disabled video agent after migration';
  END IF;
END
$$;

INSERT INTO rag_data.rag_collections (organization_slug, name, slug)
VALUES ('engineering', 'Org fixture', 'fixture-rag-scope'),
       (NULL, 'Global fixture', 'fixture-rag-scope');

DO $$
BEGIN
  IF (SELECT name FROM rag_data.rag_get_collection_by_slug('fixture-rag-scope', 'engineering'))
      IS DISTINCT FROM 'Org fixture'
    OR (SELECT name FROM rag_data.rag_get_collection_by_slug('fixture-rag-scope', 'finance'))
      IS DISTINCT FROM 'Global fixture'
    OR to_regclass('rag_data.rag_feedback_signals') IS NULL
    OR pg_get_function_result(
      'rag_data.rag_search(uuid,text,rag_data.vector,integer,double precision)'::regprocedure
    ) NOT LIKE '%enrichment_version text%'
  THEN
    RAISE EXCEPTION 'Expected the organization-scoped RAG functions and feedback table';
  END IF;
END
$$;

SET LOCAL ROLE orchestrator_app;
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.agents WHERE status = 'active') THEN
    RAISE EXCEPTION 'The application role cannot read the active agent catalog';
  END IF;
END
$$;

ROLLBACK;

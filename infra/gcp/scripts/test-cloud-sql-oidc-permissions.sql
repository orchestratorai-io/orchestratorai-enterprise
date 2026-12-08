BEGIN;

CREATE TABLE authz.fixture_private (id integer PRIMARY KEY);
ALTER TABLE authz.fixture_private ENABLE ROW LEVEL SECURITY;
INSERT INTO authz.fixture_private VALUES (1);

DO $$
DECLARE
  helper regprocedure;
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_roles
    WHERE rolname = 'orchestrator_app' AND (rolsuper OR rolbypassrls OR rolcreatedb OR rolcreaterole)
  ) OR pg_has_role('orchestrator_app', 'cloudsqlsuperuser', 'MEMBER') THEN
    RAISE EXCEPTION 'The API login still has administrative privileges';
  END IF;

  IF NOT pg_has_role('orchestrator_app', 'service_role', 'USAGE')
    OR NOT has_table_privilege('service_role', 'hr.new_hires', 'SELECT')
  THEN
    RAISE EXCEPTION 'Existing service-role access outside authz must remain available';
  END IF;

  IF EXISTS (
    SELECT 1 FROM unnest(ARRAY['anon', 'authenticated', 'service_role']) AS r(role_name)
    WHERE has_schema_privilege(r.role_name, 'authz', 'USAGE')
       OR has_table_privilege(r.role_name, 'authz.users', 'SELECT, INSERT')
       OR has_table_privilege(r.role_name, 'authz.auth_identity_links', 'SELECT, INSERT, UPDATE')
  ) THEN
    RAISE EXCEPTION 'Compatibility roles must not receive the API login permissions';
  END IF;

  IF NOT has_database_privilege('postgres', current_database(), 'CREATE')
    OR NOT has_database_privilege('postgres', current_database(), 'TEMPORARY')
    OR NOT has_schema_privilege('postgres', 'public', 'CREATE')
    OR NOT has_table_privilege('postgres', 'orchestrator_deploy.schema_migrations', 'INSERT')
  THEN
    RAISE EXCEPTION 'The migrator must keep its administrative permissions';
  END IF;

  FOREACH helper IN ARRAY ARRAY[
    'public.cleanup_expired_pii_mappings()'::regprocedure,
    'public.decrypt_pii_value(bytea)'::regprocedure,
    'public.delete_user_pii_data(uuid)'::regprocedure,
    'public.encrypt_pii_value(text)'::regprocedure,
    'public.extend_pii_expiration(uuid, integer)'::regprocedure
  ] LOOP
    IF NOT EXISTS (
      SELECT 1 FROM pg_proc WHERE oid = helper AND prosecdef
        AND proconfig @> ARRAY['search_path=pg_catalog, pg_temp']
    ) OR has_function_privilege('orchestrator_app', helper, 'EXECUTE')
      OR NOT has_function_privilege('postgres', helper, 'EXECUTE')
    THEN
      RAISE EXCEPTION 'PII helper % has unexpected search path or privileges', helper;
    END IF;
  END LOOP;

  IF EXISTS (
    SELECT 1 FROM pg_class
    WHERE oid IN ('public.checkpoint_migrations'::regclass, 'public.checkpoints'::regclass,
                  'public.checkpoint_blobs'::regclass, 'public.checkpoint_writes'::regclass)
      AND relowner <> 'postgres'::regrole
  ) OR (SELECT array_agg(v ORDER BY v) FROM public.checkpoint_migrations)
    IS DISTINCT FROM ARRAY[0, 1, 2, 3, 4]
  THEN
    RAISE EXCEPTION 'The migrator must own the checkpoint schema objects and version ledger';
  END IF;
END
$$;

SET LOCAL ROLE orchestrator_app;

DO $$
BEGIN
  IF NOT has_database_privilege(current_user, current_database(), 'CREATE')
    OR has_database_privilege(current_user, current_database(), 'TEMPORARY')
    OR has_schema_privilege(current_user, 'public', 'CREATE')
    OR has_table_privilege(current_user, 'public.checkpoint_migrations', 'INSERT, UPDATE, DELETE')
  THEN
    RAISE EXCEPTION 'The SDK login must keep database CREATE but lose other DDL and version writes';
  END IF;
  BEGIN
    CREATE TABLE public.fixture_checkpoint (id integer PRIMARY KEY);
    RAISE EXCEPTION 'Runtime unexpectedly created a permanent table in public';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
  BEGIN
    CREATE TEMPORARY TABLE fixture_checkpoint_temp (id integer PRIMARY KEY);
    RAISE EXCEPTION 'Runtime unexpectedly created a temporary table';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
  BEGIN
    PERFORM public.extend_pii_expiration('f0000000-0000-4000-8000-000000000030');
    RAISE EXCEPTION 'Runtime unexpectedly called a PII maintenance helper';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END
$$;

DO $$
DECLARE
  fixture_user constant uuid := 'f0000000-0000-4000-8000-000000000010';
  admin_user constant uuid := 'f0000000-0000-4000-8000-000000000020';
BEGIN
  IF NOT row_security_active('authz.users') OR NOT row_security_active('authz.auth_identity_links') THEN
    RAISE EXCEPTION 'Identity access must use explicit RLS policies';
  END IF;

  INSERT INTO authz.users (id, email, display_name, organization_slug, status)
  VALUES (fixture_user, 'member@example.invalid', 'Fixture member', NULL, 'active'),
         (admin_user, 'admin@example.invalid', 'Fixture admin', 'engineering', 'active');

  INSERT INTO authz.auth_identity_links (user_id, issuer, subject, email, raw_claims)
  VALUES (fixture_user, 'https://oidc.example.invalid', 'test-subject', 'member@example.invalid', '{}')
  ON CONFLICT (issuer, subject) DO UPDATE SET
    user_id = EXCLUDED.user_id, email = EXCLUDED.email, raw_claims = EXCLUDED.raw_claims;
  INSERT INTO authz.auth_identity_links (user_id, issuer, subject, email, raw_claims)
  VALUES (fixture_user, 'https://oidc.example.invalid', 'test-subject', 'member@example.invalid', '{"fixture":true}')
  ON CONFLICT (issuer, subject) DO UPDATE SET
    user_id = EXCLUDED.user_id, email = EXCLUDED.email, raw_claims = EXCLUDED.raw_claims;

  IF (SELECT id FROM authz.users WHERE email = 'member@example.invalid') IS DISTINCT FROM fixture_user
    OR (SELECT user_id FROM authz.auth_identity_links
        WHERE issuer = 'https://oidc.example.invalid' AND subject = 'test-subject'
          AND raw_claims = '{"fixture":true}') IS DISTINCT FROM fixture_user
    OR EXISTS (SELECT 1 FROM authz.rbac_get_user_organizations(fixture_user))
    OR authz.rbac_has_permission(fixture_user, 'engineering', 'agents:execute') IS DISTINCT FROM false
  THEN
    RAISE EXCEPTION 'Identity provisioning and refresh must work without granting tenant access';
  END IF;

  INSERT INTO authz.rbac_user_org_roles (user_id, organization_slug, role_id)
  SELECT fixture_user, 'engineering', id FROM authz.rbac_roles WHERE name = 'member';
  INSERT INTO authz.rbac_user_org_roles (user_id, organization_slug, role_id)
  SELECT admin_user, '*', id FROM authz.rbac_roles WHERE name = 'super-admin';

  IF NOT EXISTS (
    SELECT 1 FROM authz.rbac_get_user_organizations(fixture_user)
    WHERE organization_slug = 'engineering' AND role_name = 'member' AND NOT is_global
  ) OR EXISTS (
    SELECT 1 FROM authz.rbac_get_user_organizations(fixture_user) WHERE organization_slug <> 'engineering'
  ) OR authz.rbac_has_permission(fixture_user, 'engineering', 'agents:execute') IS DISTINCT FROM true
    OR authz.rbac_has_permission(fixture_user, 'finance', 'agents:execute') IS DISTINCT FROM false
    OR authz.rbac_has_permission(admin_user, 'finance', 'admin:roles') IS DISTINCT FROM true
  THEN
    RAISE EXCEPTION 'RBAC must preserve scoped membership and deliberately granted global roles';
  END IF;

  IF has_table_privilege(current_user, 'authz.users', 'UPDATE, DELETE, TRUNCATE')
    OR has_table_privilege(current_user, 'authz.rbac_roles', 'INSERT, UPDATE, DELETE, TRUNCATE')
    OR has_table_privilege(current_user, 'authz.rbac_audit_log', 'UPDATE, DELETE, TRUNCATE')
    OR has_table_privilege(current_user, 'authz.fixture_private', 'SELECT, INSERT, UPDATE, DELETE')
    OR has_schema_privilege(current_user, 'authz', 'CREATE')
    OR has_schema_privilege(current_user, 'orchestrator_deploy', 'USAGE')
  THEN
    RAISE EXCEPTION 'The API login received permissions outside its allowlist';
  END IF;
END
$$;

SET LOCAL ROLE authenticated;
DO $$
BEGIN
  BEGIN
    PERFORM id FROM authz.users WHERE email = 'member@example.invalid';
    RAISE EXCEPTION 'The authenticated database role unexpectedly read an identity';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END
$$;

ROLLBACK;

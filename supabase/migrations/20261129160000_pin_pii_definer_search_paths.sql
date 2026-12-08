-- These legacy PII helpers execute with the migration owner's privileges.
-- Keep catalog resolution independent of the caller's search path. Application
-- relations already have explicit schemas; qualify the crypto lookups as well.
BEGIN;

ALTER FUNCTION public.cleanup_expired_pii_mappings() SET search_path = pg_catalog, pg_temp;
ALTER FUNCTION public.delete_user_pii_data(uuid) SET search_path = pg_catalog, pg_temp;
ALTER FUNCTION public.extend_pii_expiration(uuid, integer) SET search_path = pg_catalog, pg_temp;

CREATE OR REPLACE FUNCTION public.decrypt_pii_value(ciphertext bytea) RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path = pg_catalog, pg_temp
    AS $$
BEGIN
  -- Check if pgsodium is available
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_extension WHERE extname = 'pgsodium') THEN
    RAISE WARNING 'pgsodium extension not enabled - cannot decrypt';
    RETURN NULL;
  END IF;

  -- Use pgsodium's crypto_secretbox_open for decryption
  RETURN pg_catalog.convert_from(
    pgsodium.crypto_secretbox_open(
      ciphertext,
      (SELECT key_id FROM pgsodium.key WHERE name = 'pii_encryption_key' LIMIT 1)
    ),
    'UTF8'
  );
EXCEPTION
  WHEN OTHERS THEN
    RAISE WARNING 'Decryption failed: %. Returning null.', SQLERRM;
    RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public.encrypt_pii_value(plaintext text) RETURNS bytea
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path = pg_catalog, pg_temp
    AS $$
BEGIN
  -- Check if pgsodium is available
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_extension WHERE extname = 'pgsodium') THEN
    RAISE WARNING 'pgsodium extension not enabled - returning null for encryption';
    RETURN NULL;
  END IF;

  -- Use pgsodium's crypto_secretbox for symmetric encryption
  -- The key is managed by Supabase's Vault
  RETURN pgsodium.crypto_secretbox(
    pg_catalog.convert_to(plaintext, 'UTF8'),
    pgsodium.crypto_secretbox_noncegen(),
    (SELECT key_id FROM pgsodium.key WHERE name = 'pii_encryption_key' LIMIT 1)
  );
EXCEPTION
  WHEN OTHERS THEN
    RAISE WARNING 'Encryption failed: %. Returning null.', SQLERRM;
    RETURN NULL;
END;
$$;

COMMIT;

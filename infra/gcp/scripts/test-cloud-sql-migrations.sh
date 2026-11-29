#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
MIGRATIONS_DIR="$REPO_ROOT/supabase/migrations"
EXCLUSIONS_FILE="$SCRIPT_DIR/../database/cloud-sql-excluded-migrations.txt"
bash "$REPO_ROOT/scripts/assert-node-runtime.sh"
docker_host="$(docker context inspect --format '{{.Endpoints.docker.Host}}')"
if [[ "$docker_host" != unix://* || "${DOCKER_HOST-$docker_host}" != unix://* ]]; then
  echo "ERROR: The Cloud SQL migration fixture requires a local Docker Unix socket." >&2
  exit 1
fi
state="$(mktemp -d)"

cleanup() {
  local status=$?
  trap - EXIT
  if [ -s "$state/container" ]; then
    docker rm -fv "$(cat "$state/container")" >/dev/null || status=1
  fi
  rm -rf -- "$state"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

docker run \
  --detach \
  --cidfile "$state/container" \
  -e POSTGRES_PASSWORD=test-password \
  -e POSTGRES_DB=orchestrator_ai \
  -p 127.0.0.1::5432 \
  pgvector/pgvector:pg15 >/dev/null

binding="$(docker port "$(cat "$state/container")" 5432/tcp)"
[[ "$binding" =~ ^127\.0\.0\.1:[1-9][0-9]*$ ]]
PGPORT="${binding##*:}"
export PGHOST=127.0.0.1
export PGPORT
export PGUSER=postgres
export PGDATABASE=orchestrator_ai
export PGPASSWORD=test-password

for attempt in $(seq 1 30); do
  if pg_isready >/dev/null 2>&1; then
    break
  fi
  if [ "$attempt" -eq 30 ]; then
    echo "ERROR: PostgreSQL test container did not become ready." >&2
    exit 1
  fi
  sleep 1
done

psql -X -v ON_ERROR_STOP=1 >/dev/null <<'SQL'
CREATE ROLE cloudsqlsuperuser NOLOGIN;
CREATE ROLE orchestrator_app LOGIN CREATEROLE CREATEDB;
GRANT cloudsqlsuperuser TO orchestrator_app;
SQL

"$SCRIPT_DIR/migrate-cloud-sql.sh"
ledger() {
  psql -X -v ON_ERROR_STOP=1 -Atc "
    SELECT migration_name, status, sha256, applied_at
    FROM orchestrator_deploy.schema_migrations
    ORDER BY migration_name COLLATE \"C\";
  "
}
ledger > "$state/first"

{
  printf '%s\n' 'cloud-sql-baseline-v1|applied'
  find "$MIGRATIONS_DIR" -type f -name '*.sql' | while IFS= read -r path; do
    name="$(basename "$path")"
    if rg -Fxq "$name" "$EXCLUSIONS_FILE"; then
      printf '%s|excluded\n' "$name"
    else
      printf '%s|applied\n' "$name"
    fi
  done
} | LC_ALL=C sort > "$state/expected"
cut -d '|' -f 1,2 "$state/first" | diff -u "$state/expected" -

psql -X -v ON_ERROR_STOP=1 -f "$SCRIPT_DIR/test-cloud-sql-oidc-permissions.sql"
node "$SCRIPT_DIR/test-cloud-sql-checkpointer.mjs" write

# Model the privileges and checkpoint ownership left by an earlier deployment.
psql -X -v ON_ERROR_STOP=1 <<'SQL'
GRANT TEMPORARY ON DATABASE orchestrator_ai TO PUBLIC, orchestrator_app;
GRANT CREATE ON SCHEMA public TO PUBLIC, orchestrator_app;
ALTER TABLE public.checkpoint_migrations OWNER TO orchestrator_app;
ALTER TABLE public.checkpoints OWNER TO orchestrator_app;
ALTER TABLE public.checkpoint_blobs OWNER TO orchestrator_app;
ALTER TABLE public.checkpoint_writes OWNER TO orchestrator_app;
SQL

"$SCRIPT_DIR/migrate-cloud-sql.sh"
ledger > "$state/repeat"
diff -u "$state/first" "$state/repeat"

psql -X -v ON_ERROR_STOP=1 -f "$SCRIPT_DIR/test-cloud-sql-schema.sql"
psql -X -v ON_ERROR_STOP=1 -f "$SCRIPT_DIR/test-cloud-sql-oidc-permissions.sql"
node "$SCRIPT_DIR/test-cloud-sql-checkpointer.mjs" read
printf 'Migration ledger unchanged on replay (%s applied, %s excluded).\n' \
  "$(awk -F '|' '$2=="applied"{n++} END{print n}' "$state/first")" \
  "$(awk -F '|' '$2=="excluded"{n++} END{print n}' "$state/first")"

echo "Cloud SQL migration test passed."

#!/usr/bin/env bash
set -euo pipefail
umask 077
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

bash scripts/assert-node-runtime.sh
local_docker="$(docker context inspect --format '{{.Endpoints.docker.Host}}')"
if [[ "$local_docker" != unix://* ]]; then
  echo "The integration fixture requires a local Docker Unix socket." >&2
  exit 1
fi
if [[ ! -x node_modules/.bin/turbo ]]; then
  echo "Install the lockfile dependencies with npm ci." >&2
  exit 1
fi
export TURBO_TELEMETRY_DISABLED=1
case "${1-}" in
  '') npm run build -- --filter=@orchestratorai/platform-api ;;
  --full) npm run build -- --force ;;
  *) echo "Usage: npm run test:integration:fixture -- [--full]" >&2; exit 2 ;;
esac

state="$(mktemp -d "${TMPDIR:-/tmp}/oai-http.XXXXXXXX")"
fixture="oai-http-$(openssl rand -hex 8)"
db="$fixture-db"
auth="$fixture-auth"
rest="$fixture-rest"
gateway="$fixture-kong"
network_id=""
api_pid=""
phase="fixture setup"
cleanup() {
  local status=$? file id cleanup_failed=0
  trap - EXIT
  if [[ -n "$api_pid" ]]; then
    if kill -0 "$api_pid" 2>/dev/null; then kill "$api_pid"; fi
    wait "$api_pid" 2>/dev/null || :
  fi
  for file in "$state"/*.cid; do
    [[ -s "$file" ]] || continue
    id="$(cat "$file")"
    docker rm -v -f "$id" >/dev/null || cleanup_failed=1
  done
  if [[ -n "$network_id" ]]; then
    docker network rm "$network_id" >/dev/null || cleanup_failed=1
  fi
  find "$state" -type f -delete
  rmdir "$state"
  if (( cleanup_failed )); then echo "Fixture cleanup failed for $fixture." >&2; fi
  if (( status )); then echo "Integration fixture failed during $phase ($status)." >&2; fi
  exit "$(( status ? status : cleanup_failed ))"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

start_container() {
  local name="$1"
  shift
  docker run -d --name "$name" --cidfile "$state/$name.cid" --network "$fixture" "$@"
}

wait_for() {
  local attempt
  for ((attempt=0; attempt<60; attempt++)); do
    if "$@" >/dev/null 2>&1; then return; fi
    sleep 1
  done
  return 1
}

read_api_list() {
  awk -v key="$1" '
    /^[[:space:]]*\[/ { api = ($0 == "[api]") }
    api && $1 == key {
      if ($0 !~ /\[[[:space:]]*"[a-zA-Z_][a-zA-Z_0-9]*"([[:space:]]*,[[:space:]]*"[a-zA-Z_][a-zA-Z_0-9]*")*[[:space:]]*\]/) exit 1
      sub(/^.*\[/, ""); sub(/\].*$/, ""); gsub(/[[:space:]"]/, "")
      print
      found++
    }
    END { if (found != 1) exit 1 }
  ' supabase/config.toml
}

# Setup commands may emit generated credentials on failure. Keep raw logs private.
setup_fixture() {
  POSTGRES_PASSWORD="$(openssl rand -hex 24)"
  export POSTGRES_PASSWORD
  GOTRUE_JWT_SECRET="$(openssl rand -hex 32)"
  export GOTRUE_JWT_SECRET
  SUPABASE_TEST_PASSWORD="$(openssl rand -hex 24)"
  export SUPABASE_TEST_PASSWORD
  CREDENTIALS_ENCRYPTION_KEY="$(openssl rand -base64 32)"
  export CREDENTIALS_ENCRYPTION_KEY
  fixture_token() {
    ROLE="$1" node -e '
      const crypto = require("node:crypto");
      const encode = (o) => Buffer.from(JSON.stringify(o)).toString("base64url");
      const header = encode({alg: "HS256", typ: "JWT"});
      const body = encode({role: process.env.ROLE, iss: "supabase", exp: Math.floor(Date.now()/1000)+3600});
      const signature = crypto.createHmac("sha256",process.env.GOTRUE_JWT_SECRET).update(header+"."+body).digest("base64url");
      console.log(header+"."+body+"."+signature);
    '
  }
  anon="$(fixture_token anon)"
  service="$(fixture_token service_role)"
  phase="database startup"
  network_id="$(docker network create "$fixture")"
  start_container "$db" -p 127.0.0.1::5432 -e POSTGRES_PASSWORD public.ecr.aws/supabase/postgres:17.6.1.167 >/dev/null
  wait_for docker exec "$db" pg_isready -U postgres -h 127.0.0.1
  db_port="$(docker port "$db" 5432/tcp)"
  [[ "$db_port" == 127.0.0.1:* ]]
  docker exec -i -e POSTGRES_PASSWORD "$db" psql -U supabase_admin -d postgres -Xq -v ON_ERROR_STOP=1 <<'SQL'
\getenv fixture_password POSTGRES_PASSWORD
SELECT format('ALTER ROLE supabase_auth_admin PASSWORD %L', :'fixture_password') \gexec
SELECT format('ALTER ROLE authenticator PASSWORD %L', :'fixture_password') \gexec
SELECT format('ALTER ROLE supabase_storage_admin PASSWORD %L', :'fixture_password') \gexec
SQL
  phase="Auth and Storage migrations"
  # GoTrue's own migrations create the auth tables.
  export GOTRUE_DB_DATABASE_URL="postgres://supabase_auth_admin:${POSTGRES_PASSWORD}@${db}:5432/postgres"
  start_container "$auth" \
    -e GOTRUE_DB_DATABASE_URL -e GOTRUE_JWT_SECRET \
    -e GOTRUE_DB_DRIVER=postgres -e GOTRUE_API_HOST=0.0.0.0 -e GOTRUE_API_PORT=9999 \
    -e API_EXTERNAL_URL=http://localhost -e GOTRUE_SITE_URL=http://localhost \
    -e GOTRUE_EXTERNAL_EMAIL_ENABLED=true -e GOTRUE_MAILER_AUTOCONFIRM=true \
    -e GOTRUE_JWT_ADMIN_ROLES=service_role -e GOTRUE_JWT_AUD=authenticated \
    public.ecr.aws/supabase/gotrue:v2.196.0 >/dev/null
  run() { docker exec -i "$db" psql -U supabase_admin -d postgres -X -q -v ON_ERROR_STOP=1 "$@"; }
  wait_for docker exec "$auth" wget -q -T 2 -O /dev/null http://127.0.0.1:9999/health
  export DATABASE_URL="postgres://supabase_storage_admin:${POSTGRES_PASSWORD}@${db}:5432/postgres"
  export ANON_KEY="$anon" SERVICE_KEY="$service" PGRST_JWT_SECRET="$GOTRUE_JWT_SECRET"
  start_container "$fixture-storage" \
    -e DATABASE_URL -e ANON_KEY -e SERVICE_KEY -e PGRST_JWT_SECRET \
    -e "POSTGREST_URL=http://$rest:3000" -e STORAGE_BACKEND=file -e FILE_STORAGE_BACKEND_PATH=/var/lib/storage \
    -e TENANT_ID=fixture -e REGION=fixture -e GLOBAL_S3_BUCKET=fixture -e FILE_SIZE_LIMIT=52428800 \
    public.ecr.aws/supabase/storage-api:v1.72.1 >/dev/null
  wait_for docker exec "$fixture-storage" node -e '
    fetch("http://127.0.0.1:5000/status", { signal: AbortSignal.timeout(2000) })
      .then(response => { if (!response.ok) process.exitCode = 1; })
  '
  phase="baseline and migrations"
  printf 'ADMIN_USER_PASSWORD=%s\n' "$SUPABASE_TEST_PASSWORD" > "$state/personas.env"
  BOOTSTRAP_DB_CONTAINER="$db" BOOTSTRAP_ENV_FILE="$state/personas.env" bash scripts/baseline/bootstrap.sh
  migration_count="$(run -Atc 'SELECT count(*) FROM public.deployment_migrations')"

  phase="PostgREST and gateway"
  schemas="$(read_api_list schemas)"
  search_path="$(read_api_list extra_search_path)"
  export PGRST_JWT_SECRET="$GOTRUE_JWT_SECRET"
  export PGRST_DB_URI="postgres://authenticator:${POSTGRES_PASSWORD}@${db}:5432/postgres"
  start_container "$rest" -e PGRST_DB_URI -e PGRST_JWT_SECRET \
    -e PGRST_DB_ANON_ROLE=anon -e "PGRST_DB_SCHEMAS=$schemas" -e "PGRST_DB_EXTRA_SEARCH_PATH=$search_path" \
    public.ecr.aws/supabase/postgrest:v16.2 >/dev/null
  cat > "$state/kong.yml" <<YAML
_format_version: "2.1"
services:
  - name: auth
    url: http://$auth:9999
    routes:
      - name: auth
        paths: [/auth/v1]
        strip_path: true
  - name: rest
    url: http://$rest:3000
    routes:
      - name: rest
        paths: [/rest/v1]
        strip_path: true
  - name: storage
    url: http://$fixture-storage:5000
    routes:
      - name: storage
        paths: [/storage/v1]
        strip_path: true
YAML
  chmod 644 "$state/kong.yml"
  start_container "$gateway" -p 127.0.0.1::8000 \
    -e KONG_DATABASE=off -e KONG_DECLARATIVE_CONFIG=/opt/fixture-kong.yml -e KONG_ADMIN_LISTEN=off \
    -v "$state/kong.yml:/opt/fixture-kong.yml:ro" public.ecr.aws/supabase/kong:2.8.1 >/dev/null
  gateway_port="$(docker port "$gateway" 8000/tcp)"
  [[ "$gateway_port" == 127.0.0.1:* ]]
  supabase_url="http://$gateway_port"
  db_url="postgresql://postgres:${POSTGRES_PASSWORD}@${db_port}/postgres"
  gatehouse_key="$(node -e 'const crypto = require("node:crypto"); const pair = crypto.generateKeyPairSync("ec", { namedCurve: "P-256" }); console.log(JSON.stringify({ ...pair.privateKey.export({ format: "jwk" }), kid: "oai11-fixture" }));')"
  export PLATFORM_API_HOST=127.0.0.1
  export PLATFORM_API_PORT=0
  export PLATFORM_API_LISTENER_FILE="$state/api-listener"
  export PLATFORM_API_URL=http://127.0.0.1:0
  export PUBLIC_WEB_URL="$PLATFORM_API_URL"
  export DATABASE_URL="$db_url"
  export TEST_DATABASE_URL="$db_url"
  export BUSINESS_DB_PROVIDER=postgresql
  export BUSINESS_POSTGRESQL_URL="$db_url"
  export BUSINESS_CHANGE_STREAM_PROVIDER=none
  export SUPABASE_URL="$supabase_url"
  export SUPABASE_ANON_KEY="$anon"
  export SUPABASE_SERVICE_ROLE_KEY="$service"
  export SUPABASE_TEST_USER=admin-user@orchestratorai.io
  export JWT_SECRET="$GOTRUE_JWT_SECRET"
  export AUTH_PROVIDER=supabase
  export CONFIG_PROVIDER=local
  export DB_PROVIDER=supabase_pg
  export RAG_PROVIDER=supabase_pg
  export STORAGE_PROVIDER=supabase_storage
  export LLM_PROVIDER=fine_control
  export OBSERVABILITY_PROVIDER=database_events
  export WORK_PROVIDER=flow
  export CHECKPOINTER_PROVIDER=postgres
  export AMBIENT_LISTENERS_ENABLED=false
  export WORKFLOW_WORKER_ENABLED=false
  export WORKFLOW_WORKER_POLL_MS=1000
  export WORKFLOW_WORKER_MAX_CONCURRENT=3
  export WORKFLOW_WORKER_LEASE_SECONDS=120
  export WORKFLOW_PROVIDER_CONCURRENCY='{"ollama":2}'
  export DECISION_BASE_URL="$supabase_url"
  export OLLAMA_BASE_URL="$supabase_url"
  export DEFAULT_LLM_PROVIDER=ollama
  export DEFAULT_LLM_MODEL=llama3.2
  export EMBEDDING_MODEL=nomic-embed-text
  export MEDIA_STORAGE_BUCKET=media
  export GATEHOUSE_SIGNING_KEY="$gatehouse_key"
}

setup_fixture >"$state/setup.log" 2>&1
printf 'PostgREST schemas: %s\nSearch path: %s\nRecorded migrations: %s\n' "$schemas" "$search_path" "$migration_count"
printf 'Loopback bindings: Postgres %s, gateway %s\n' "$db_port" "$supabase_url"
export ENV_FILES_DISABLED=true

probe_http() {
  curl --noproxy '*' --max-time 2 -fsS -o /dev/null "$1"
}

phase="gateway readiness"
wait_for probe_http "$SUPABASE_URL/auth/v1/health"
wait_for probe_http "$SUPABASE_URL/storage/v1/status"
wait_for probe_http "$SUPABASE_URL/rest/v1/"

if [[ "${1-}" == --full ]]; then
  phase="lint, types, unit and DB specs"
  result=0
  env -i HOME="$HOME" PATH="$PATH" CI=1 NO_COLOR=1 TEST_DATABASE_URL="$TEST_DATABASE_URL" npm run test:all \
    >"$state/full-gate.log" 2>&1 || result=$?
  awk '/^(Node |lint |types |apps\/|packages\/|transport-types|Lint and types)/' "$state/full-gate.log"
  if (( result != 0 )); then exit "$result"; fi
fi

phase="API startup"
(cd apps/api && exec node dist/main.js) >"$state/api.log" 2>&1 &
api_pid=$!
for ((attempt=0; attempt<60; attempt++)); do
  kill -0 "$api_pid"
  if [[ -s "$PLATFORM_API_LISTENER_FILE" ]]; then break; fi
  sleep 1
done
PLATFORM_API_URL="$(cat "$PLATFORM_API_LISTENER_FILE")"
[[ "$PLATFORM_API_URL" =~ ^http://127\.0\.0\.1:[1-9][0-9]*$ ]]
export PLATFORM_API_PORT="${PLATFORM_API_URL##*:}"
wait_for probe_http "$PLATFORM_API_URL/health"
printf 'API listener: %s\n' "$PLATFORM_API_URL"

phase="HTTP specs"
status=0
npm run test:integration >"$state/tests.log" 2>&1 || status=$?
# Publish Jest suite counts without response bodies or credential diagnostics.
awk '/^(PASS |FAIL |Test Suites:|Tests:|Snapshots:|Time:)/' "$state/tests.log"
exit "$status"

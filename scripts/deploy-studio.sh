#!/usr/bin/env bash
# Deploy orchestratorai-enterprise on the Mac Studio (enterprise.orchestratorai.io).
#
#   scripts/deploy-studio.sh            pull main, migrate local Supabase, check the live schema still
#                                       matches baseline + migrations (scripts/baseline/check-drift.sh),
#                                       run every test suite
#                                       (scripts/test-all.sh; a failure or a skip stops the deploy),
#                                       build, restart, health-check, observability smoke
#   scripts/deploy-studio.sh --no-pull  deploy the working tree as-is
#
# Wraps `deploy-platform.sh local` (nginx on :7777, which the native cloudflared
# tunnel routes the public hostnames to). Docker builds started from an ssh
# session cannot reach the macOS keychain that Docker Desktop's credential
# helper uses, so the helper is disabled for the build and restored after.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"   # readlink: works via the ~/.local/bin symlink
cd "${ROOT_DIR}"
export PATH="$PATH:/usr/local/bin:/opt/homebrew/bin:$HOME/.local/bin"

if [[ "${1:-}" != "--no-pull" ]]; then
  if [[ -n "$(git status --porcelain)" ]]; then
    echo "Working tree is dirty; commit or stash first (or use --no-pull to deploy as-is)." >&2
    git status --short >&2
    exit 1
  fi
  git pull -q --ff-only origin main
fi
bash scripts/assert-node-runtime.sh
echo "Deploying $(git log --oneline -1)"

# Apply any new migrations to the database this deployment actually reads.
#
# This used to call `supabase migration up --local`, which targets port 54322 —
# the project in supabase/config.toml. The deployed containers read 6011 via
# docker-compose.cloudflare.yml. Every migration run by this script therefore
# went to a database the live site never reads. migrate-deployed.sh resolves the
# target from the compose configuration and refuses to run if it cannot prove
# the match.
./scripts/migrate-deployed.sh

# The live schema must be exactly what the repository builds (baseline plus
# migrations): a change made by hand, or a migration that never ran, stops here.
./scripts/baseline/check-drift.sh

# Never ship on a red or partly skipped suite. After the migrations, because
# the database specs need them.
./scripts/test-all.sh

DOCKER_CFG="$HOME/.docker/config.json"
BACKUP=""
if [[ -f "${DOCKER_CFG}" ]] && grep -q '"credsStore"' "${DOCKER_CFG}"; then
  BACKUP="$(mktemp "${DOCKER_CFG}.bak.XXXX")"
  cp "${DOCKER_CFG}" "${BACKUP}"
  python3 - "${DOCKER_CFG}" <<'PY'
import json, sys
p = sys.argv[1]; d = json.load(open(p))
d.pop("credsStore", None); d.pop("credHelpers", None)
json.dump(d, open(p, "w"), indent=2)
PY
  trap 'cp "${BACKUP}" "${DOCKER_CFG}"; rm -f "${BACKUP}"' EXIT
fi

export CF_PUBLIC_URL="${CF_PUBLIC_URL:-https://enterprise.orchestratorai.io}"
export CF_LOCAL_PORT="${CF_LOCAL_PORT:-7777}"
DOCKER_BUILDKIT=1 ./scripts/deploy-platform.sh local

# Public check through Cloudflare.
for _ in $(seq 1 30); do
  if curl -fsS -m 10 "${CF_PUBLIC_URL}/api/health" >/dev/null 2>&1; then
    echo "Live: ${CF_PUBLIC_URL} ($(git rev-parse --short HEAD))"
    # Observability must work too: usage, the event log and the live stream.
    if ! ./scripts/smoke-observability.sh; then
      echo "Deployed and live, but observability is broken (see above)." >&2
      exit 1
    fi
    exit 0
  fi
  sleep 2
done
echo "Deployed locally but ${CF_PUBLIC_URL}/api/health did not answer; check the cloudflared tunnel." >&2
exit 1

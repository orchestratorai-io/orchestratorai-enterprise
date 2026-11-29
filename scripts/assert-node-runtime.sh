#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
expected_node="v$(cat "$root/.nvmrc")"
expected_npm="$(node -p 'require(process.argv[1]).packageManager' "$root/package.json")"
actual_node="$(node --version)"
actual_npm="npm@$(npm --version)"
if [[ "$actual_node" != "$expected_node" || "$actual_npm" != "$expected_npm" ]]; then
  printf 'Expected Node %s and %s, got %s and %s. Run nvm install, nvm use, then select the pinned npm version.\n' \
    "$expected_node" "$expected_npm" "$actual_node" "$actual_npm" >&2
  exit 1
fi
printf 'Node %s, %s\n' "$actual_node" "$actual_npm"

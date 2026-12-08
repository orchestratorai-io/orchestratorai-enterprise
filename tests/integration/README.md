# Integration tests (HTTP, real services)

Jest suite under `tests/integration/` hits the live platform API (see `helpers/ports.ts` for base URL). Tests run **sequentially** (`maxWorkers: 1`) because later suites reuse auth state.

## Files

| File | Focus |
|------|--------|
| `00-prerequisites.spec.ts` | Environment / prerequisites |
| `01-auth.spec.ts` | Auth endpoints on the platform API |
| `02-health.spec.ts` | Platform `/health` |
| `06-admin.spec.ts` | Admin endpoints on the platform API |

Run from repo root:

```bash
npm run test:integration
```

Focused shortcuts: `npm run test:integration:auth`, `:health`, `:admin`.

Requires the platform API and Supabase. Use `npm run dev:all`.

## Disposable loopback fixture

With Docker running locally, install the pinned Node version and dependencies, then run:

```sh
nvm install && nvm use
npm install --global npm@10.9.9
npm ci
npm run test:integration:fixture
```

Pass `-- --full` to force all builds and run lint, types, unit tests and
database specs before API startup.

The command builds the API and its workspace dependencies, then starts a fresh
Supabase stack and API on dynamically allocated IPv4 loopback ports. Auth and
Storage initialize their schemas first. The baseline bootstrap loads the schema
and seed and replays the post-cutoff migrations, recording the migration ledger.
PostgREST reads the exposed schemas and extra search path from
`supabase/config.toml` after that replay. The fixture generates its own
credentials, disables repository dotenv files, and removes its services and
temporary files when the HTTP suite exits. The API binds port zero itself and
writes its assigned loopback address to a private file for the test runner.

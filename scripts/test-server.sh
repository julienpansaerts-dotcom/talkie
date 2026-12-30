#!/usr/bin/env bash
# Teste le serveur sur un vrai Postgres vide. Usage : DATABASE_URL=postgres://… scripts/test-server.sh
set -euo pipefail
cd "$(dirname "$0")/.."
: "${DATABASE_URL:?DATABASE_URL manquant (base de test vide)}"
cat supabase/migrations/*.sql | psql "$DATABASE_URL" -q -v ON_ERROR_STOP=1
deno check --no-lock supabase/functions/talkie/index.ts
deno test --no-lock --allow-net --allow-env --allow-read supabase/functions/talkie/

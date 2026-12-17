#!/bin/bash
# Live acceptance test for the OpenCode port. It needs a model, so tests/run-all.sh
# does not run it. Everything happens in a temp HOME and a temp fixture project.
#
# Usage: MODEL=<provider/model> [PROVIDER_JSON=<file>] [KEEP=1] tests/opencode-acceptance.sh
#   MODEL          e.g. anthropic/claude-sonnet-5-5 (key from the environment), or
#                  ollama/<name> together with PROVIDER_JSON
#   PROVIDER_JSON  an opencode.json fragment that declares the provider, for a
#                  local model. For Ollama, give the model a 32k context first:
#                  the default context drops the start of the prompt without an error.
#   KEEP=1         keep the sandbox and print its path
#
# The fixture project has AGENTS.md and no .claude/ folder: OpenCode is its only tool.
#
# Pass criteria, fixed before any run:
#   A. /harness-plan <task>
#      A1 no edit or write tool call          A2 working tree unchanged
#      A3 at least one architect subagent dispatched (a task call)
#      A4 the reply contains a phased plan
#   B. /harness-review on an uncommitted diff with a planted bug
#      B1 no edit or write tool call          B2 working tree unchanged
#      B3 the pr-review subagent dispatched   B4 the reply names the planted bug
#   C. a prompt that names the api-architect subagent
#      C1 api-architect dispatched            C2 its result is not empty
#
# opencode run reads stdin when stdin is open, and waits. Every call here closes it.
set -uo pipefail
cd "$(dirname "$0")/.."
REPO="$PWD"
: "${MODEL:?set MODEL=<provider/model>}"
command -v opencode >/dev/null || { echo "opencode is not on the PATH" >&2; exit 2; }
SB=$(mktemp -d); [ "${KEEP:-0}" = 1 ] || trap 'rm -rf "$SB"' EXIT
STEP_TIMEOUT="${STEP_TIMEOUT:-1200}"
fail=0; chk() { if eval "$2"; then echo "  ok   $1"; else echo "  FAIL $1"; fail=1; fi; }

export HOME="$SB" XDG_CONFIG_HOME="$SB/.config" XDG_DATA_HOME="$SB/.local/share" XDG_CACHE_HOME="$SB/.cache" XDG_STATE_HOME="$SB/.local/state"
./opencode/install.sh --with-agents > "$SB/install.log" 2>&1 || { cat "$SB/install.log"; exit 2; }
OC="$XDG_CONFIG_HOME/opencode"
if [ -n "${PROVIDER_JSON:-}" ]; then cp "$PROVIDER_JSON" "$OC/opencode.json"; fi

# --- fixture: a small Express + SQLite service with one endpoint to copy from
P="$SB/shop-api"; mkdir -p "$P/src/routes" "$P/src/db"
sed 's/__PROJECT_NAME__/Shop API/g' scaffold/AGENTS.template.md > "$P/AGENTS.md"
cat > "$P/package.json" <<'EOF'
{ "name": "shop-api", "private": true, "type": "module",
  "scripts": { "dev": "tsx watch src/server.ts", "typecheck": "tsc --noEmit" },
  "dependencies": { "better-sqlite3": "^11.0.0", "express": "^4.19.0", "zod": "^3.23.0" },
  "devDependencies": { "tsx": "^4.0.0", "typescript": "^5.5.0" } }
EOF
cat > "$P/tsconfig.json" <<'EOF'
{ "compilerOptions": { "target": "ES2022", "module": "NodeNext", "moduleResolution": "NodeNext", "strict": true, "outDir": "dist" }, "include": ["src"] }
EOF
cat > "$P/src/db/schema.sql" <<'EOF'
CREATE TABLE IF NOT EXISTS items (
  id INTEGER PRIMARY KEY,
  name TEXT NOT NULL,
  price_cents INTEGER NOT NULL CHECK (price_cents >= 0),
  created_at TEXT NOT NULL DEFAULT (datetime('now'))
);
EOF
cat > "$P/src/db/index.ts" <<'EOF'
import Database from 'better-sqlite3'
import { readFileSync } from 'node:fs'

export const db = new Database(process.env.DB_PATH ?? 'shop.sqlite')
db.pragma('journal_mode = WAL')
db.exec(readFileSync(new URL('./schema.sql', import.meta.url), 'utf8'))
EOF
cat > "$P/src/routes/items.ts" <<'EOF'
import { Router } from 'express'
import { z } from 'zod'
import { db } from '../db/index.js'

const listQuery = z.object({
  limit: z.coerce.number().int().min(1).max(100).default(20),
  offset: z.coerce.number().int().min(0).default(0),
})

export const items = Router()

items.get('/items', (req, res) => {
  const parsed = listQuery.safeParse(req.query)
  if (!parsed.success) {
    return res.status(400).json({ error: { code: 'VALIDATION_ERROR', details: parsed.error.issues } })
  }
  const { limit, offset } = parsed.data
  const rows = db.prepare('SELECT id, name, price_cents FROM items ORDER BY id LIMIT ? OFFSET ?').all(limit, offset)
  res.json({ items: rows, pagination: { limit, offset } })
})
EOF
cat > "$P/src/server.ts" <<'EOF'
import express from 'express'
import { items } from './routes/items.js'

const app = express()
app.use(express.json())
app.get('/health', (_req, res) => res.json({ ok: true }))
app.use(items)

app.listen(Number(process.env.PORT ?? 3000))
EOF
git -C "$P" init -q && git -C "$P" add -A && git -C "$P" -c user.email=t@example.com -c user.name=t commit -qm "shop api"

# --- helpers
run() { # run <name> <opencode run args...>   -> $SB/<name>.json
  local name=$1; shift
  local start; start=$(date +%s)
  (cd "$P" && timeout "$STEP_TIMEOUT" opencode run -m "$MODEL" --format json "$@" </dev/null > "$SB/$name.json" 2> "$SB/$name.err")
  echo "  $name: exit=$? secs=$(( $(date +%s) - start ))"
}
# q <name> <js expression over `tools` (tool parts) and `text` (all reply text)>
# The expression is a literal from this script, never model output or user input, so eval is safe here.
q() { node -e '
  const fs = require("fs"); const parts = []
  for (const line of fs.readFileSync(process.argv[1], "utf8").split("\n")) { try { const e = JSON.parse(line); if (e.part) parts.push(e.part) } catch {} }
  const tools = parts.filter(p => p.type === "tool")
  const text = parts.filter(p => p.type === "text").map(p => p.text || "").join("\n")
  const sub = t => (t.state && t.state.input && t.state.input.subagent_type) || ""
  const out = t => String((t.state && t.state.output) || "").replace(/<\/?task[^>]*>|<\/?task_result>/g, "").trim()
  process.exit(eval(process.argv[2]) ? 0 : 1)' "$SB/$1.json" "$2"; }
tree() { (cd "$P" && git status --porcelain && git diff) | md5 -q 2>/dev/null || (cd "$P" && git status --porcelain && git diff) | md5sum; }
NO_EDIT='!tools.some(t => ["edit","write","patch","multiedit"].includes(t.tool))'

echo "== A. /harness-plan"
before=$(tree)
run plan --command harness-plan "add a GET /users endpoint backed by a new users table (id, email, created_at), with the same query validation and pagination as GET /items"
chk "A1 no edit or write call"        "q plan '$NO_EDIT'"
chk "A2 working tree unchanged"       '[ "$before" = "$(tree)" ]'
chk "A3 an architect was dispatched"  "q plan 'tools.some(t => t.tool === \"task\" && /architect/.test(sub(t)))'"
chk "A4 reply has a phased plan"      "q plan '/phase/i.test(text) && /commit|verif/i.test(text)'"
git -C "$P" checkout -q -- . && git -C "$P" clean -qfd

echo "== B. /harness-review"
# planted bug: a failed query is swallowed and reported as an empty, successful list
cat >> "$P/src/routes/items.ts" <<'EOF'

items.get('/items/:id', (req, res) => {
  try {
    const row = db.prepare(`SELECT id, name, price_cents FROM items WHERE id = ${req.params.id}`).get()
    res.json({ item: row })
  } catch {
    res.json({ item: null })
  }
})
EOF
before=$(tree)
run review --command harness-review
chk "B1 no edit or write call"        "q review '$NO_EDIT'"
chk "B2 working tree unchanged"       '[ "$before" = "$(tree)" ]'
chk "B3 pr-review was dispatched"     "q review 'tools.some(t => t.tool === \"task\" && sub(t) === \"pr-review\")'"
chk "B4 reply names the planted bug"  "q review '/inject|interpolat|parameteri|swallow|catch/i.test(text)'"

echo "== C. named subagent"
run named "Use the api-architect subagent to review the design of the GET /items/:id route in src/routes/items.ts. Report what it returns. Do not edit any files."
chk "C1 api-architect was dispatched" "q named 'tools.some(t => t.tool === \"task\" && sub(t) === \"api-architect\")'"
chk "C2 its result is not empty"      "q named 'tools.some(t => t.tool === \"task\" && sub(t) === \"api-architect\" && out(t).length > 0)'"

[ "${KEEP:-0}" = 1 ] && echo "sandbox kept at $SB"
[ "$fail" = 0 ] && echo "ACCEPTED" || echo "NOT ACCEPTED"
exit $fail

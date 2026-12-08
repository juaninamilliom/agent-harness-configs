#!/bin/bash
# bin/claude-fit against a fake `claude` that records its args and model env. No network.
set -euo pipefail
cd "$(dirname "$0")/.."
SB=$(mktemp -d); trap 'rm -rf "$SB"' EXIT
fail=0; chk() { if eval "$2"; then echo "  ok  $1"; else echo "  FAIL $1"; fail=1; fi; }

cat > "$SB/claude" <<'EOF'
#!/bin/bash
printf 'ARGS:'; printf ' [%s]' "$@"; echo
for v in ANTHROPIC_DEFAULT_OPUS_MODEL ANTHROPIC_DEFAULT_SONNET_MODEL ANTHROPIC_SMALL_FAST_MODEL ANTHROPIC_MODEL CLAUDE_CODE_SUBAGENT_MODEL; do
  eval "echo $v=\${$v:-}"
done
EOF
chmod +x "$SB/claude"
fit() { env -u HARNESS_MAX_MODEL -u ANTHROPIC_API_KEY -u ANTHROPIC_BASE_URL -u ANTHROPIC_MODEL -u CLAUDE_CODE_SUBAGENT_MODEL \
          -u ANTHROPIC_DEFAULT_OPUS_MODEL -u ANTHROPIC_DEFAULT_SONNET_MODEL -u ANTHROPIC_SMALL_FAST_MODEL \
          CLAUDE_BIN="$SB/claude" CURL_BIN="$SB/curl" XDG_CACHE_HOME="$SB/cache" "$@"; }

out=$(fit bin/claude-fit --resume abc)
chk "no ceiling = passthrough"          'grep -qx "ARGS: \[--resume\] \[abc\]" <<<"$out" && grep -qx "ANTHROPIC_DEFAULT_OPUS_MODEL=" <<<"$out"'

out=$(fit bin/claude-fit --max-model sonnet)
chk "sonnet: opus alias remapped"       'grep -qx "ANTHROPIC_DEFAULT_OPUS_MODEL=claude-sonnet-5-5" <<<"$out"'
chk "sonnet: sonnet alias untouched"    'grep -qx "ANTHROPIC_DEFAULT_SONNET_MODEL=" <<<"$out"'
chk "sonnet: starts on ceiling"         'grep -q "^ARGS: \[--model\] \[claude-sonnet-5-5\]" <<<"$out"'
chk "flag not forwarded"                '! grep -q "max-model" <<<"$out"'

out=$(fit bin/claude-fit --max-model=sonnet --model opus -p hi)
chk "explicit opus clamped"             'grep -q "\[--model\] \[claude-sonnet-5-5\]" <<<"$out" && ! grep -q "\[opus\]" <<<"$out"'
chk "print mode gets haiku fallback"    'grep -q "\[--fallback-model\] \[claude-haiku-5-5\]" <<<"$out"'

out=$(fit HARNESS_MAX_MODEL=sonnet bin/claude-fit --model haiku)
chk "env ceiling; lower model kept"     'grep -q "\[--model\] \[haiku\]" <<<"$out"'

out=$(fit HARNESS_MAX_MODEL=sonnet ANTHROPIC_MODEL=claude-opus-5-5 CLAUDE_CODE_SUBAGENT_MODEL=opus bin/claude-fit)
chk "env models clamped"                'grep -qx "ANTHROPIC_MODEL=claude-sonnet-5-5" <<<"$out" && grep -qx "CLAUDE_CODE_SUBAGENT_MODEL=claude-sonnet-5-5" <<<"$out"'
chk "no --model added when env sets it" '! grep -q "\[--model\]" <<<"$out"'

out=$(fit bin/claude-fit --max-model haiku --fallback-model sonnet -p x)
chk "haiku: both aliases remapped"      'grep -qx "ANTHROPIC_DEFAULT_OPUS_MODEL=claude-haiku-5-5" <<<"$out" && grep -qx "ANTHROPIC_DEFAULT_SONNET_MODEL=claude-haiku-5-5" <<<"$out"'
chk "haiku: fallback clamped"           'grep -q "\[--fallback-model\] \[claude-haiku-5-5\]" <<<"$out"'

out=$(fit HARNESS_SONNET_MODEL=claude-sonnet-9 bin/claude-fit --max-model sonnet)
chk "model ID override"                 'grep -qx "ANTHROPIC_DEFAULT_OPUS_MODEL=claude-sonnet-9" <<<"$out"'

# --- auto: fake curl answers per model from FAKE_CODES ("opus=404 sonnet=200 ..."),
# logs each probed model, and checks the key arrives on stdin, never in argv.
cat > "$SB/curl" <<'EOF'
#!/bin/bash
hdr=$(cat); case "$hdr" in "x-api-key: "*) ;; *) echo 999; exit 0 ;; esac
case "$*" in *sk-test*) echo 998; exit 0 ;; esac
m=$(printf '%s' "$*" | sed -E 's/.*"model":"([^"]+)".*/\1/')
echo "$m" >> "$PROBES"
for kv in $FAKE_CODES; do case "$m" in *"${kv%%=*}"*) echo "${kv#*=}"; exit 0 ;; esac; done
echo 200
EOF
chmod +x "$SB/curl"; export PROBES="$SB/probes"

out=$(fit FAKE_CODES="opus=403 sonnet=200" bin/claude-fit 2>&1)
chk "no API key: never probed"          '[ ! -s "$PROBES" ] && grep -qx "ANTHROPIC_DEFAULT_OPUS_MODEL=" <<<"$out"'

out=$(fit ANTHROPIC_API_KEY=sk-test-a FAKE_CODES="opus=403" bin/claude-fit 2>&1)
chk "API key + no opus: capped sonnet"  'grep -qx "ANTHROPIC_DEFAULT_OPUS_MODEL=claude-sonnet-5-5" <<<"$out" && grep -q "capping models at sonnet" <<<"$out"'
chk "key sent on stdin, not argv"       '! grep -qE "^99[89]$" "$PROBES" && grep -q opus "$PROBES"'

: > "$PROBES"; out=$(fit ANTHROPIC_API_KEY=sk-test-a FAKE_CODES="opus=403" bin/claude-fit 2>&1)
chk "result cached per key"             '[ ! -s "$PROBES" ] && grep -qx "ANTHROPIC_DEFAULT_OPUS_MODEL=claude-sonnet-5-5" <<<"$out"'

out=$(fit ANTHROPIC_API_KEY=sk-test-b FAKE_CODES="opus=404 sonnet=404" bin/claude-fit 2>&1)
chk "API key + haiku only: capped"      'grep -qx "ANTHROPIC_DEFAULT_SONNET_MODEL=claude-haiku-5-5" <<<"$out"'

out=$(fit ANTHROPIC_API_KEY=sk-test-c bin/claude-fit 2>&1)
chk "unrestricted key: passthrough"     'grep -qx "ANTHROPIC_DEFAULT_OPUS_MODEL=" <<<"$out" && ! grep -q "\\[--model\\]" <<<"$out"'

out=$(fit ANTHROPIC_API_KEY=sk-test-d FAKE_CODES="opus=401" bin/claude-fit 2>&1)
chk "bad key/outage: no cap, no cache"  'grep -qx "ANTHROPIC_DEFAULT_OPUS_MODEL=" <<<"$out" && grep -q "HTTP 401" <<<"$out" && [ $(ls "$SB/cache/claude-fit" | wc -l) -eq 3 ]'

: > "$PROBES"; out=$(fit ANTHROPIC_API_KEY=sk-test-e HARNESS_MAX_MODEL=none bin/claude-fit 2>&1)
chk "none opts out with a key"          '[ ! -s "$PROBES" ] && grep -qx "ANTHROPIC_DEFAULT_OPUS_MODEL=" <<<"$out"'

chk "bad ceiling rejected"              '! fit bin/claude-fit --max-model gpt >/dev/null 2>&1'

[ "$fail" = 0 ] && echo "claude-fit test passed"
exit $fail

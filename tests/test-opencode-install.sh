#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
SB=$(mktemp -d); trap 'rm -rf "$SB"' EXIT
fail=0; chk() { if eval "$2"; then echo "  ok  $1"; else echo "  FAIL $1"; fail=1; fi; }

# Containment baseline: the real OpenCode config dir must be unaffected by a sandboxed install.
real_cfg="${XDG_CONFIG_HOME:-$HOME/.config}/opencode"
real_before=$(ls -laR "$real_cfg" 2>/dev/null | grep -v node_modules | md5 -q 2>/dev/null || ls -laR "$real_cfg" 2>/dev/null | md5sum) || real_before=none

OC="$SB/.config/opencode"
./opencode/install.sh "$OC" > "$SB/install.log" 2>&1
chk "commands installed"          'test -f "$OC/commands/harness-plan.md" && test -f "$OC/commands/harness-worktree.md" && test -f "$OC/commands/harness-worktree-remove.md"'
chk "all six commands"            '[ "$(ls "$OC/commands" | wc -l | tr -d " ")" = "6" ]'
chk "skills installed"            'test -f "$OC/skills/harness-plan/SKILL.md" && grep -q "^name: harness-plan$" "$OC/skills/harness-plan/SKILL.md"'
chk "all six skills"              '[ "$(find "$OC/skills" -name SKILL.md | wc -l | tr -d " ")" = "6" ]'
chk "AGENTS.md installed"         'grep -q "Read the code first" "$OC/AGENTS.md"'
chk "opencode.json not touched"   '! test -f "$OC/opencode.json"'
chk "agents not installed by default" '! test -d "$OC/agents"'

printf '# My rules\nmy own rule\n' > "$OC/AGENTS.md"
./opencode/install.sh "$OC" > "$SB/install2.log" 2>&1
./opencode/install.sh "$OC" > "$SB/install3.log" 2>&1
chk "existing rules kept"         'grep -q "my own rule" "$OC/AGENTS.md"'
chk "harness block merged"        'grep -q "Read the code first" "$OC/AGENTS.md"'
chk "idempotent: one block"       '[ "$(grep -c "agent-harness-config:begin" "$OC/AGENTS.md")" = "1" ]'
chk "backup written"              'grep -q "my own rule" "$OC/AGENTS.md.bak"'

./opencode/install.sh --with-agents "$OC" > "$SB/install4.log" 2>&1
chk "generic agents converted"    '[ "$(ls "$OC/agents" | wc -l | tr -d " ")" = "16" ]'
chk "graph agents skipped"        '! test -e "$OC/agents/claim-refuter.md" && ! test -e "$OC/agents/plan-investigator.md"'
chk "no claude-only frontmatter"  '! grep -lE "^(tools|color|model|name):" "$OC"/agents/*.md'
chk "every agent is a subagent"   '[ "$(grep -l "^mode: subagent$" "$OC"/agents/*.md | wc -l | tr -d " ")" = "16" ]'
chk "tools mapped to permission"  'grep -q "^  \"\*\": deny$" "$OC/agents/api-architect.md" && grep -q "\"git \*\": allow" "$OC/agents/api-architect.md" && ! grep -q "^  edit:" "$OC/agents/api-architect.md"'
chk "restricted agents deny by default" '[ "$(grep -l "^  \"\*\": deny$" "$OC"/agents/*.md | wc -l | tr -d " ")" = "$(grep -l "^tools:" plugins/harness/agents/*.md | grep -vcE "plan-investigator|claim-refuter|finding-refuter")" ]'
chk "rules name the reviewer"     'grep -q "\`pr-review\` subagent" "$OC/AGENTS.md"'
chk "plan command dispatches"     'grep -q "dispatch it with the task" "$OC/commands/harness-plan.md"'
chk "review command never edits"  'grep -q "never edits files" "$OC/commands/harness-review.md" && grep -q "pr-review" "$OC/commands/harness-review.md"'
chk "suggested config asks on edit" 'node -e "process.exit(JSON.parse(require(\"fs\").readFileSync(\"opencode/opencode.suggested.json\")).permission.edit===\"ask\"?0:1)"'
chk "project file is AGENTS.md first" 'grep -q "AGENTS.md (or CLAUDE.md)" "$OC/agents/pr-review.md" && ! grep -hE "CLAUDE\.md" "$OC"/agents/*.md | grep -vq "AGENTS.md (or CLAUDE.md)"'
chk "names unqualified"           '! grep -l "harness:" "$OC"/agents/*.md'
chk "examples stripped"           '! grep -qE "^description:.*(<example>|Examples:)" "$OC"/agents/*.md'
printf -- '---\ndescription: mine\nmode: subagent\n---\nmy agent\n' > "$OC/agents/pr-review.md"
./opencode/install.sh --with-agents "$OC" > "$SB/install5.log" 2>&1
chk "user agent never overwritten" 'grep -q "my agent" "$OC/agents/pr-review.md" && grep -qi "skipped" "$SB/install5.log"'

# --project: a project's own architects (Claude format) become OpenCode agents; templates don't.
P="$SB/proj"; mkdir -p "$P/.claude/agents"
cp plugins/harness/agents/api-architect.md "$P/.claude/agents/payments-architect.md"
sed -i.orig 's/^name: .*/name: payments-architect/' "$P/.claude/agents/payments-architect.md" && rm "$P/.claude/agents/payments-architect.md.orig"
cp scaffold/agents/_domain-architect.template.md "$P/.claude/agents/"
printf 'no frontmatter here\n' > "$P/.claude/agents/notes.md"
./opencode/install.sh --project "$P" > "$SB/install6.log" 2>&1
chk "project architect converted" 'grep -q "^mode: subagent$" "$P/.opencode/agents/payments-architect.md" && ! grep -qE "^(tools|color|model|name):" "$P/.opencode/agents/payments-architect.md"'
chk "project templates skipped"   '! ls "$P/.opencode/agents" | grep -q template'
chk "non-agent file skipped, run continues" 'grep -q "not an agent file" "$SB/install6.log" && ! test -e "$P/.opencode/agents/notes.md"'
chk "project mode leaves global config alone" '[ "$(ls "$OC/agents" | wc -l | tr -d " ")" = "16" ]'
./opencode/install.sh --project "$SB/empty-proj" > "$SB/install7.log" 2>&1
chk "project without agents is a no-op" 'grep -q "no project architects" "$SB/install7.log"'

# --project input is not written by the harness. One row per finding in
# docs/opencode-converter-findings.md: the converter grants only what it understood
# (deny by default) and skips any file outside the accepted format.
Q="$SB/proj2"; QA="$Q/.opencode/agents"; mkdir -p "$Q/.claude/agents" "$SB/outside"
fx()   { printf -- '---\nname: %s\ndescription: d\n%b---\nbody\n' "$1" "$2" > "$Q/.claude/agents/$1.md"; }
raw()  { printf -- '---\n%b---\nbody\n' "$2" > "$Q/.claude/agents/$1.md"; }
perm() { sed -n '/^permission:/,/^---$/p' "$QA/$1.md" | sed '1d;$d;s/^ *//' | tr '\n' ';'; }
want() { if test -f "$QA/$1.md" && [ "$(perm "$1")" = "$2" ]; then echo "  ok  $1 -> ${2:-no permission block}"; else echo "  FAIL $1: got '$(perm "$1" 2>/dev/null)' want '$2'"; fail=1; fi; }
skip() { if ! test -e "$QA/$1.md" && grep -F "$Q/.claude/agents/$1.md" "$SB/install8.log" | grep -qF "$2"; then echo "  ok  $1 skipped: $2"; else echo "  FAIL $1 should be skipped with: $2"; fail=1; fi; }
DENY='"*": deny;'; READ='read:;"*": allow;"*.env": ask;"*.env.*": ask;"*.env.example": allow;'

fx comma          'tools: Read, Grep, Glob, Bash(git:*)\n'
fx empty-tools    'tools:\n'
fx bash-all       'tools: Read, Bash\n'
fx edit           'tools: Read, Write, Edit\n'
fx unknown-allow  'tools: Grep, mcp__db__query, Read(./src/**)\n'
fx deny-wins      'tools: Read, Bash(git:*), Bash(git push:*)\ndisallowedTools: Bash(git:*), Read\n'
fx deny-bash-star 'tools: Read, Bash\ndisallowedTools: Bash(*)\n'
fx inherit        ''
fx inherit-deny   'disallowedTools: Write, Bash(rm:*)\n'
fx inherit-scoped 'disallowedTools: Read(./secrets/**), Bash\n'
raw folded        'name: folded\ndescription: >\n  first line\n  second line\ntools: Read\n'
fx block-list     'tools:\n  - Read\n  - Grep\n'
fx unindented     'tools:\n- Read\n'
fx flow-list      'tools: [Read, Grep]\n'
fx commented      'tools: Read, Grep # read only\n'
fx quoted         'tools: "Read, Grep"\n'
fx spaced-key     'tools : Read\n'
fx quoted-key     '"tools": Read\n'
fx capital-key    'Tools: Read\n'
fx skill-key      'allowed-tools: Read\n'
fx twice          'tools: Read\ntools: Read, Bash\n'
fx empty-deny     'disallowedTools:\n'
fx unknown-deny   'disallowedTools: mcp__db__drop\n'
raw indented-keys '  name: indented-keys\n  tools: Read\n'
raw hidden-key    'name: hidden-key\ndescription: d\n  tools: Read\n'
raw stale-src     'name: stale-out\ndescription: d\ntools: Read\n'
fx removed-src    'tools: Read\n'
fx ctor-deny      'disallowedTools: constructor\n'
raw ctrl-char     'name: ctrl-char\ndescription: a\x7fb\xc2\x85c\ntools: Read\n'
fx ctrl-pattern   'tools: Bash(git\x7f:*)\n'
raw traversal     'name: ../../outside/escaped\ndescription: d\n'
fx dangling       ''
./opencode/install.sh --project "$Q" > "$SB/install8.pre.log" 2>&1
raw stale-src     'name: stale-out\ndescription: d\ntools:\n  - Read\n'
rm "$Q/.claude/agents/removed-src.md"; mkdir "$QA/a-directory.md"
rm "$QA/dangling.md" && ln -s "$SB/outside/via-link.md" "$QA/dangling.md"
./opencode/install.sh --project "$Q" > "$SB/install8.log" 2>&1

want comma          "$DENY${READ}grep: allow;glob: allow;bash:;\"git *\": ask;"
want empty-tools    "$DENY"
want bash-all       "$DENY${READ}bash: ask;"
want edit           "$DENY${READ}edit: ask;"
want unknown-allow  "${DENY}grep: allow;"
chk  "unmapped allow entries are reported" '[ "$(grep -c "unknown-allow.md: not granted" "$SB/install8.log")" = "2" ]'
want deny-wins      "${DENY}bash:;\"git push *\": ask;\"git *\": deny;"
want deny-bash-star "$DENY$READ"
want inherit        ""
want inherit-deny   'edit: deny;bash:;"rm *": deny;'
want inherit-scoped 'read: deny;bash: deny;'
want folded         "$DENY$READ"
chk  "folded description is kept"       'grep -q "^description: \"first line second line\"$" "$QA/folded.md"'
skip block-list     'must be on one line'
skip unindented     'not a "key: value" line'
skip flow-list      'is not a tool name'
skip commented      'is not a tool name'
skip quoted         'is not a tool name'
skip spaced-key     'not a "key: value" line'
skip quoted-key     'not a "key: value" line'
skip capital-key    'must be spelled tools or disallowedTools'
skip skill-key      'must be spelled tools or disallowedTools'
skip twice          'appears twice'
skip empty-deny     'disallowedTools is empty'
skip unknown-deny   'has no OpenCode permission to deny'
skip indented-keys  'must be on one line'
skip hidden-key     'keys start at column 0'
skip ctor-deny      'has no OpenCode permission to deny'
skip ctrl-pattern   'is not a tool name'
chk "control characters are dropped from a description" 'grep -q "^description: \"abc\"$" "$QA/ctrl-char.md"'
chk "skipped source: its earlier output (named by name:) is removed" 'test -f "$Q/.claude/agents/stale-src.md" && ! test -e "$QA/stale-out.md" && grep -q "stale-out.md" "$SB/install8.log"'
chk "deleted source: its earlier output is removed" '! test -e "$QA/removed-src.md"'
chk "a directory in the way does not stop the run" 'test -d "$QA/a-directory.md" && test -f "$QA/comma.md"'
chk "the harness own agents are granted as allow" 'grep -q "\"git \*\": allow" "$OC/agents/api-architect.md" && ! grep -q "\"git \*\": ask" "$OC/agents/api-architect.md"'
chk "name cannot leave the agents dir"  'grep -q "not a plain slug" "$SB/install8.log" && ! test -e "$SB/outside/escaped.md"'
chk "symlinked target is not followed"  'grep -q "target is a symlink" "$SB/install8.log" && ! test -e "$SB/outside/via-link.md"'
R="$SB/proj3"; mkdir -p "$R/.claude/agents" "$R/.opencode" && cp "$Q/.claude/agents/comma.md" "$R/.claude/agents/" && ln -s "$SB/outside" "$R/.opencode/agents"
if ./opencode/install.sh --project "$R" > "$SB/install9.log" 2>&1; then linked=0; else linked=1; fi
chk "symlinked agents dir is refused"   '[ "$linked" = 1 ] && grep -q "refusing to write outside" "$SB/install9.log" && [ -z "$(ls "$SB/outside")" ]'

# Behavioral: when the opencode CLI is present, prove OpenCode itself accepts everything.
if command -v opencode >/dev/null; then
  git -C "$SB/proj" init -q
  export HOME="$SB" XDG_CONFIG_HOME="$SB/.config" XDG_DATA_HOME="$SB/.local/share" XDG_CACHE_HOME="$SB/.cache" XDG_STATE_HOME="$SB/.local/state"
  (cd "$SB/proj" && opencode debug config > "$SB/cfg.out" 2>&1)
  chk "opencode: config valid"    'grep -q "\"harness-plan\"" "$SB/cfg.out" && ! grep -q "Configuration is invalid" "$SB/cfg.out"'
  (cd "$SB/proj" && opencode debug skill > "$SB/skill.out" 2>&1)
  chk "opencode: skills listed"   'grep -q "\"name\": \"harness-review\"" "$SB/skill.out"'
  (cd "$SB/proj" && opencode debug agent api-architect > "$SB/agent.out" 2>&1)
  chk "opencode: agent loads"     'grep -q "\"mode\": \"subagent\"" "$SB/agent.out"'
  (cd "$SB/proj" && opencode debug agent payments-architect > "$SB/pagent.out" 2>&1)
  chk "opencode: project agent loads" 'grep -q "\"mode\": \"subagent\"" "$SB/pagent.out"'
  # OpenCode's own resolution of the converted fixtures: what the agent can and cannot call.
  git -C "$Q" init -q
  octools() { (cd "$Q" && opencode debug agent "$1" 2>/dev/null) | node -e '
    let s=""; process.stdin.on("data",d=>s+=d).on("end",()=>{ const a=JSON.parse(s.slice(s.indexOf("{")));
      console.log(a.mode+" "+Object.entries(a.tools).filter(([k,v])=>v&&k!=="invalid").map(([k])=>k).sort().join(",")) })'; }
  chk "opencode: comma list -> read-only + bash"  '[ "$(octools comma)" = "subagent bash,glob,grep,read" ]'
  chk "opencode: empty tools -> no tools"         '[ "$(octools empty-tools)" = "subagent " ]'
  chk "opencode: unmapped entries grant nothing"  '[ "$(octools unknown-allow)" = "subagent grep" ]'
  chk "opencode: edit allow enables write"        '[ "$(octools edit)" = "subagent edit,read,write" ]'
  chk "opencode: inherit keeps every tool"        'octools inherit | grep -q "bash,edit,glob,grep,read" '
  chk "opencode: project grant of bash is ask"    '(cd "$Q" && opencode debug agent bash-all 2>/dev/null) | node -e "let s=\"\";process.stdin.on(\"data\",d=>s+=d).on(\"end\",()=>{const r=JSON.parse(s.slice(s.indexOf(\"{\"))).permission.filter(x=>x.permission===\"bash\");process.exit(r[r.length-1].action===\"ask\"?0:1)})"'
  chk "opencode: inherit + deny drops edit"       'octools inherit-deny | grep -q "bash" && ! octools inherit-deny | grep -qE "[ ,](edit|write)(,|$)"'
  (cd "$Q" && opencode debug agent deny-wins > "$SB/dw.out" 2>&1)
  chk "opencode: bash deny is the last git rule"  'node -e "const s=require(\"fs\").readFileSync(\"$SB/dw.out\",\"utf8\");const r=JSON.parse(s.slice(s.indexOf(\"{\"))).permission.filter(x=>x.permission===\"bash\");const g=r.filter(x=>x.pattern.startsWith(\"git\"));process.exit(g.length===2&&g[1].pattern===\"git *\"&&g[1].action===\"deny\"?0:1)"'
else
  echo "  skip opencode CLI checks (opencode not installed)"
fi

real_after=$(ls -laR "$real_cfg" 2>/dev/null | grep -v node_modules | md5 -q 2>/dev/null || ls -laR "$real_cfg" 2>/dev/null | md5sum) || real_after=none
chk "real opencode config untouched" '[ "$real_before" = "$real_after" ]'

exit $fail

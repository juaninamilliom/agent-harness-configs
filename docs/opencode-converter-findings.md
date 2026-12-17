# OpenCode agent converter: findings and fix

`opencode/convert-agents.mjs` turns Claude Code agent files into OpenCode
subagents. This file lists every defect found in it during the December 2026
evaluation, and how each one is closed. `tests/test-opencode-install.sh` has
one fixture per row.

## The defect

A converted agent could hold more access than its Claude Code file intended.
Two things combined to cause it:

- The converter read frontmatter with a hand-written, line-by-line parser. A
  line it misread was ignored.
- OpenCode allows every tool by default. The converter wrote deny rules for
  the tools an agent lacked, so anything it failed to read stayed allowed.

The exposure began when `install.sh --project` started feeding the converter
files the harness did not write.

## The fix

- **Deny by default.** An agent with a `tools` line converts to `"*": deny`
  followed by one allow per tool the converter recognised. OpenCode takes the
  last matching rule and matches the permission name by wildcard, so the
  leading deny covers every tool the file does not name.
- **One accepted input format.** Frontmatter lines are `key: value` at column
  0, and `tools` / `disallowedTools` are one unquoted, comma-separated line.
  A file outside the format is skipped with a message that names the line.
- **A project file's grant is `ask`.** In Claude Code a `tools` line makes a
  tool available, and the user's settings still decide whether it prompts. An
  OpenCode agent rule comes after the user's config and wins. So for a
  project's own agents, a granted tool with side effects (bash, edit,
  webfetch, websearch, task, skill, todowrite) is written as `ask`. Read,
  grep, glob and list are written as `allow`. The harness's own agents are
  written as `allow` throughout.
- **Contained writes.** With `--within`, output stays inside the project and
  no symlink is followed.

Facts this rests on, read from OpenCode 1.19.6 (`opencode debug agent` and
the binary):

- Rule choice is `findLast` over the merged rule list, with wildcard matching
  on both the permission name and the pattern.
- An agent file's `permission` block is appended after the built-in rules.
- Any permission key is accepted. OpenCode does not reject a misspelled one.
- `edit` gates both the edit and write tools.
- The built-in rules ask before reading `.env` files. A bare `read: allow`
  written after them would win, so the converter writes the `.env` rules
  again inside its `read` allow.
- `cd` is exempt from command permission checks. Every other part of a
  chained command is checked on its own.

## Findings

| # | Finding | Source | Closed by |
|---|---|---|---|
| 1 | Output could be written outside the project through a symlinked `.opencode/agents` or a symlinked target file | security review of PR #7 | PR #8: `--within`, `O_NOFOLLOW` |
| 2 | A `name:` such as `../../x` moved the output file | own review | PR #8: name must be a plain slug |
| 3 | `tools` as a YAML block list read as empty, and the agent inherited every tool | security review of PR #7 | strict format: skipped |
| 4 | `tools` as a YAML flow list, quoted, or with a trailing comment was misread | security review of PR #8 | strict format: skipped |
| 5 | An unindented list item, or a multi-line flow list, was ignored | security review of PR #8 | strict format: skipped |
| 6 | A key the parser did not match (`Tools`, `"tools"`, `tools :`, indented keys) hid the `tools` line | own review | strict format: skipped |
| 7 | A repeated `tools` key: the last one won without notice | own review | strict format: skipped |
| 8 | `disallowedTools` was ignored | security review of PR #7 | allow left out, or deny rule written |
| 9 | A `disallowedTools` entry with no OpenCode permission (an MCP tool) was dropped without notice | security review of PR #8 | covered by `"*": deny` when `tools` is present; skipped when it is absent |
| 10 | A bash deny could sit before a matching allow and lose | security review of PR #8 | denies are written after every allow |
| 11 | An empty `disallowedTools` was treated as absent | security review of PR #8 | skipped |
| 12 | An allow list had no effect on MCP tools or tools the converter did not know | own review | `"*": deny` |
| 13 | A file that is now skipped kept its earlier, looser conversion in the output folder | own review | the earlier conversion is removed |
| 14 | `tools: Read` re-allowed reading `.env` files without asking | found during the redesign | `.env` rules written again |
| 15 | A project agent's `allow` came after the user's config, so a project file could turn the user's "ask" for bash or edit into "allow" | review of the redesign | project grants with side effects are written as `ask` |
| 16 | With no `tools` line, a `Bash(p)` deny was written with a `"*": allow` in front, which overrode the user's bash rules | review of the redesign | only the deny patterns are written |
| 17 | Earlier output was looked up by source filename, and the output is named by the `name:` field, so a skipped or deleted source kept its old conversion | review of the redesign | any generated file this run did not write is removed |
| 18 | A directory at an output path stopped the whole run | review of the redesign | skipped with a message |
| 19 | `disallowedTools: constructor` passed as a known tool and was dropped | review of the redesign | tool table has no prototype |
| 20 | A control character in a description or pattern could make the output invalid YAML | review of the redesign | dropped from descriptions; a pattern is printable ASCII |

## Known limits

- A project agent prompts for each granted bash command or edit until the
  user answers "always" in OpenCode. A non-interactive `opencode run` cannot
  answer the prompt.
- The harness's own agents allow `git *` without a prompt, which includes
  `git push`, even when the user's config asks first.

- An agent with no `tools` line inherits every tool, as it does in Claude
  Code. Four of the generic agents are written that way.
- A scoped entry in `tools`, such as `Read(./src/**)`, is not granted at all,
  since OpenCode's `read` rule patterns are not the same language. The
  converter reports it.
- A YAML form outside the accepted format is skipped. It is never converted
  loosely. The message names the line to change.

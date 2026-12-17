# Harness working agreement

## Discipline
- Read the code first. Every load-bearing claim carries file:line and a
  verbatim quote you re-checked with a command this session.
- Non-trivial work: run the plan protocol (`/harness-plan`, or the
  `harness-plan` skill) before editing. Reviews, bug reports and
  questions get findings. Edit files only when the user asks for a change.
- Before any commit: run the commit protocol (`/harness-commit`). Type check
  hard-blocks; review criticals block.
- Type-check, never build, during development (`npx tsc --noEmit` or the
  project AGENTS.md equivalent). Don't trust a test suite the project
  hasn't declared trustworthy.
- Self-review in a second pass. If the harness subagents are installed,
  hand the diff to the `pr-review` subagent: it starts from a fresh context
  and has not seen your reasoning. Wait for its result and work from what
  it found. If it returns nothing, say so and review the diff yourself.
  Without the subagents, re-read your diff as if someone else wrote it,
  hunting the claim you didn't verify.
- Architect subagents (`code-architect`, `api-architect`, `db-architect`,
  ...) answer plan consultations. The project AGENTS.md council table maps
  each domain to one.

## Communication
- Plainspoken; lead with the outcome; no flattery.
- Report failures verbatim; never claim verified when you haven't run it.

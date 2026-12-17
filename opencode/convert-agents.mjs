#!/usr/bin/env node
// Convert the harness's Claude Code agent files into OpenCode subagents.
//
// Usage: node convert-agents.mjs <claude-agents-dir> <opencode-agents-dir> [--within <root>]
//   Global: <opencode-agents-dir> = ~/.config/opencode/agents
//   Project: <opencode-agents-dir> = <project>/.opencode/agents
//
// Why convert rather than copy: OpenCode validates agent frontmatter and refuses
// to start on a Claude Code file (`tools: Read, Grep` must be an object, `color:
// blue` must be a hex or theme name). Mapping, per opencode.ai/docs/agents:
//   name        -> dropped (the filename is the agent name)
//   description -> kept up to its "Examples:"/<example> block (the examples are Claude Code
//                  routing prompts, and every subagent description sits in every
//                  OpenCode prompt); harness:-qualified names become bare
//   model       -> dropped: the subagent inherits the session's model, which is
//                  what lets the same file run on a local model
//   color       -> dropped
//   tools       -> permission, deny by default: `"*": deny` first, then one
//                  allow per tool the converter recognised (table TOOL below).
//                  Bash(git:*) -> bash {"git *": allow}. OpenCode takes the
//                  LAST matching rule and matches the permission name by
//                  wildcard, so the leading deny covers every tool this file
//                  does not name: MCP tools, tools added in a later OpenCode.
//                  No tools line at all -> no permission block (inherits), as
//                  in Claude Code.
//   disallowedTools -> the allow is left out (tools present), or a deny rule
//                  is written (tools absent). Bash(p) denies go after every
//                  bash allow.
//                  OpenCode checks each part of a chained command on its
//                  own and exempts cd, so `cd <dir> && npx tsc --noEmit`
//                  passes on "npx tsc *" alone, while `git status && echo x`
//                  is denied at the echo (read from the 1.19.6 binary).
//   body        -> kept; harness:-qualified names become bare
//   CLAUDE.md   -> "AGENTS.md (or CLAUDE.md)" in description and body: OpenCode's
//                  project file is AGENTS.md, and a project set up for OpenCode
//                  alone has no CLAUDE.md for the agent to read
//
// Files whose name starts with "_" are templates (scaffold/agents/_*.template.md)
// and are skipped. The three graph agents are skipped too: they exist to be dispatched by the
// plan-graph/review-graph workflow scripts, which OpenCode cannot run.
//
// Accepted input, and nothing else. A file outside this format is skipped with
// a message in every mode, because a line this parser misreads could hide a
// `tools` key and the agent would inherit every tool:
//   - frontmatter between two `---` lines
//   - each line is `key: value` at column 0, a `#` comment, blank, or an
//     indented continuation of a key other than tools/disallowedTools
//   - `tools` and `disallowedTools` are one line, comma separated, unquoted:
//     `tools: Read, Grep, Glob, Bash(git:*)` (what Claude Code documents and
//     what /harness:make-architect writes). No YAML lists, no comments.
//   - each key appears once, spelled exactly `tools` / `disallowedTools`
// An entry in `tools` with no OpenCode equivalent (an MCP tool, a scoped
// Read(...)) is not granted and is reported. The same entry in
// `disallowedTools` skips the file when `tools` is absent, since no deny rule
// can express it.
//
// What a grant means. In Claude Code a `tools` line makes a tool available and
// the user's permission settings still decide whether it prompts. An OpenCode
// agent rule comes after the user's config and wins. So for input the harness
// did not write (--within), a grant of a tool with side effects (bash, edit,
// webfetch, websearch, task, skill, todowrite) is written as `ask`, and only
// read, grep, glob and list are written as `allow`. A project file cannot turn
// a user's "ask" into "allow". The harness's own agents are written as `allow`.
//
// A generated file in the destination that this run did not write is removed:
// its source was deleted, renamed, or is now skipped, and it may carry looser
// rules from an earlier converter.
//
// --within <root> is for input the harness did not write (a project's own
// .claude/agents). The destination must resolve inside <root>, a target that
// is a symlink is skipped, and writes never follow a symlink. In every mode an
// agent name must be a plain slug, so a `name:` field cannot point the write
// at another directory.
//
// A generated file carries MARK. Re-running overwrites generated files and never
// touches a same-named file without MARK (a user's own agent).
import fs from 'node:fs'
import path from 'node:path'

const GRAPH_AGENTS = new Set(['plan-investigator', 'claim-refuter', 'finding-refuter'])
const MARK = '# generated by agent-harness-config opencode/convert-agents.mjs - edits are overwritten'

const argv = process.argv.slice(2)
const withinAt = argv.indexOf('--within')
const within = withinAt >= 0 ? argv.splice(withinAt, 2)[1] : null
const [src, dest] = argv
if (!src || !dest || (withinAt >= 0 && !within)) {
  console.error('usage: convert-agents.mjs <claude-agents-dir> <opencode-agents-dir> [--within <root>]')
  process.exit(2)
}

const TOOL_KEYS = ['tools', 'disallowedTools']
const TOOL_KEY_LOOKALIKE = /^(allowed|disallowed)?[-_]?tools$/i

// "A, B(c, d), E" -> ["A", "B(c, d)", "E"]
function splitTools(value) {
  const out = []
  let depth = 0, current = ''
  for (const ch of value) {
    if (ch === '(') depth++
    if (ch === ')') depth--
    if (ch === ',' && depth === 0) { out.push(current.trim()); current = ''; continue }
    current += ch
  }
  out.push(current.trim())
  return out.filter(Boolean)
}

function parseFrontmatter(text) {
  const lines = text.split('\n')
  if (lines[0] !== '---') throw new Error('not an agent file: no frontmatter')
  const end = lines.indexOf('---', 1)
  if (end < 0) throw new Error('not an agent file: unterminated frontmatter')
  const fields = {}
  let current = null
  for (const [i, line] of lines.slice(1, end).entries()) {
    const where = `frontmatter line ${i + 2}`
    if (line.trim() === '' || line.startsWith('#')) continue
    if (/^\s/.test(line)) { // continuation of the previous key's value
      if (current === null || TOOL_KEYS.includes(current)) throw new Error(`${where}: ${current || 'value'} must be on one line`)
      if (/^\s+[A-Za-z][\w-]*:(\s|$)/.test(line)) throw new Error(`${where}: an indented "key:" line is ambiguous; keys start at column 0`)
      fields[current] = `${fields[current]} ${line.trim()}`.trim()
      continue
    }
    const m = line.match(/^([A-Za-z][A-Za-z0-9_-]*):(?:\s+(.*))?$/)
    if (!m) throw new Error(`${where}: not a "key: value" line`)
    const [, key, raw = ''] = m
    if (!TOOL_KEYS.includes(key) && TOOL_KEY_LOOKALIKE.test(key)) throw new Error(`${where}: key "${key}" must be spelled tools or disallowedTools`)
    if (key in fields && (TOOL_KEYS.includes(key) || key === 'name')) throw new Error(`${where}: "${key}" appears twice`)
    let value = raw.trim()
    if (TOOL_KEYS.includes(key)) {
      const entries = splitTools(value)
      for (const entry of entries) {
        if (!/^[A-Za-z_][\w-]*(\([\x20-\x27\x2a-\x7e]*\))?$/.test(entry)) throw new Error(`${where}: ${key} entry ${JSON.stringify(entry)} is not a tool name (accepted: Read, Grep, Bash(git:*), on one line)`)
      }
      if (key === 'disallowedTools' && !entries.length) throw new Error(`${where}: disallowedTools is empty`)
      fields[key] = entries
    } else {
      if (/^[>|][+-]?$/.test(value)) value = '' // YAML block scalar: the indented lines that follow are the value
      if (value.startsWith('"')) {
        try { value = JSON.parse(value) } catch { value = value.replace(/^"|"$/g, '') }
      }
      fields[key] = value.replace(/\\n/g, '\n')
    }
    current = key
  }
  return { fields, body: lines.slice(end + 1).join('\n') }
}

const unqualify = s => s.replace(/harness:([a-z0-9-]+)/g, '$1')
const projectFile = s => s.replace(/(?<![\w./-])CLAUDE\.md/g, 'AGENTS.md (or CLAUDE.md)')

// Claude Code tool -> the OpenCode permission that gates it. Emitted in this order.
const TOOL = Object.assign(Object.create(null), { // no prototype: "constructor" is not a tool
  Read: 'read', Grep: 'grep', Glob: 'glob', LS: 'list',
  Edit: 'edit', Write: 'edit', MultiEdit: 'edit', NotebookEdit: 'edit',
  WebFetch: 'webfetch', WebSearch: 'websearch', Task: 'task', Agent: 'task',
  TodoWrite: 'todowrite', Skill: 'skill',
})
const READ_ONLY = new Set(['read', 'grep', 'glob', 'list'])
const ORDER = ['read', 'grep', 'glob', 'list', 'edit', 'bash', 'webfetch', 'websearch', 'task', 'todowrite', 'skill']
// OpenCode's built-in read rules ask before a .env file. A bare `read: allow`
// placed after them would win, so the allow carries them along.
const READ_RULES = [['*', 'allow'], ['*.env', 'ask'], ['*.env.*', 'ask'], ['*.env.example', 'allow']]
const baseTool = t => t.replace(/\(.*\)$/, '')
const bashPattern = t => { const m = t.match(/^Bash\((.*)\)$/); return m ? m[1].split(':').join(' ').trim() : null }

// Returns { rules, notes }: rules is null (inherit) or an ordered list of
// [permission, action | [[pattern, action], ...]].
function toPermission(tools, disallowed = [], trusted = true) {
  const notes = []
  const grant = trusted ? 'allow' : 'ask' // for tools with side effects; see "What a grant means"
  const bashDenyAll = disallowed.some(t => t === 'Bash' || ['', '*'].includes(bashPattern(t)))
  const bashDenies = [...new Set(disallowed.map(bashPattern).filter(p => p && p !== '*'))]
  const bashRules = allows => bashDenies.length ? [...allows.filter(([p]) => !bashDenies.includes(p)), ...bashDenies.map(p => [p, 'deny'])] : allows

  if (tools === undefined) { // inherits every tool; only denies to write
    if (!disallowed.length) return { rules: null, notes }
    const denied = new Set()
    for (const tool of disallowed) {
      if (baseTool(tool) === 'Bash') continue
      if (!TOOL[baseTool(tool)]) throw new Error(`disallowedTools entry ${JSON.stringify(tool)} has no OpenCode permission to deny, and without a tools line the agent would keep it`)
      denied.add(TOOL[baseTool(tool)]) // a scoped entry such as Read(./secrets/**) denies the whole tool
    }
    if (bashDenyAll) denied.add('bash')
    const rules = ORDER.filter(key => denied.has(key)).map(key => [key, 'deny'])
    if (!bashDenyAll && bashDenies.length) rules.push(['bash', bashRules([])]) // denies only: the inherited rules stay in front
    return { rules, notes }
  }

  const granted = new Set()
  const bashAllows = []
  for (const tool of tools) {
    const pattern = bashPattern(tool)
    if (tool === 'Bash' || pattern === '*') bashAllows.unshift(['*', grant])
    else if (pattern) bashAllows.push([pattern, grant])
    else if (TOOL[tool]) granted.add(TOOL[tool])
    else notes.push(`not granted, no OpenCode equivalent: ${tool}`) // unknown, MCP, or scoped such as Read(./src/**)
  }
  for (const tool of disallowed) if (TOOL[baseTool(tool)]) granted.delete(TOOL[baseTool(tool)])
  const rules = [['*', 'deny']]
  for (const key of ORDER) {
    if (key === 'bash') {
      if (bashDenyAll || !bashAllows.length) continue
      const all = bashAllows[0][0] === '*'
      const list = bashRules(all ? [['*', grant]] : bashAllows)
      rules.push(['bash', all && list.length === 1 ? grant : list])
    } else if (granted.has(key)) rules.push([key, key === 'read' ? READ_RULES : READ_ONLY.has(key) ? 'allow' : grant])
  }
  return { rules, notes }
}

function convert(text, trusted) {
  const { fields, body } = parseFrontmatter(text)
  const description = projectFile(unqualify((fields.description || '').split(/\s*Examples?:|<example>/)[0]))
    .replace(/[\u007f-\u009f]/g, '') // JSON.stringify leaves these raw, and YAML rejects them
    .replace(/\s+/g, ' ')
    .trim()
  const out = ['---', MARK, `description: ${JSON.stringify(description)}`, 'mode: subagent']
  const { rules, notes } = toPermission(fields.tools, fields.disallowedTools, trusted)
  if (rules) {
    out.push('permission:')
    for (const [key, value] of rules) {
      const name = /^[a-z_]+$/.test(key) ? key : JSON.stringify(key)
      if (typeof value === 'string') { out.push(`  ${name}: ${value}`); continue }
      out.push(`  ${name}:`)
      for (const [pattern, action] of value) out.push(`    ${JSON.stringify(pattern)}: ${action}`)
    }
  }
  out.push('---')
  return { name: fields.name, notes, text: out.join('\n') + '\n' + projectFile(unqualify(body)) }
}

// --within: the destination, through any symlink, must stay inside <root>.
function assertInside(dir, root) {
  let existing = path.resolve(dir)
  while (!fs.existsSync(existing)) existing = path.dirname(existing)
  const real = fs.realpathSync(existing)
  if (real !== root && !real.startsWith(root + path.sep)) {
    console.error(`refusing to write outside ${root}: ${dir} resolves to ${real}`)
    process.exit(1)
  }
}
const root = within ? fs.realpathSync(within) : null
if (root) assertInside(dest, root) // before mkdir, so no directory is created elsewhere
fs.mkdirSync(dest, { recursive: true })
if (root) assertInside(dest, root)
const isSymlink = p => { try { return fs.lstatSync(p).isSymbolicLink() } catch { return false } }
const NOFOLLOW = fs.constants.O_WRONLY | fs.constants.O_CREAT | fs.constants.O_TRUNC | fs.constants.O_NOFOLLOW
const isFile = p => { try { return fs.lstatSync(p).isFile() } catch { return false } }
const generated = p => isFile(p) && fs.readFileSync(p, 'utf8').includes(MARK)
const written = new Set()
let converted = 0, skipped = 0
for (const file of fs.readdirSync(src).filter(f => f.endsWith('.md') && !f.startsWith('_')).sort()) {
  let result
  try { result = convert(fs.readFileSync(path.join(src, file), 'utf8'), !root) } catch (e) {
    console.log(`  skipped (${e.message}): ${path.join(src, file)}`)
    skipped++
    continue
  }
  const { name, text, notes } = result
  const agent = name || path.basename(file, '.md')
  if (GRAPH_AGENTS.has(agent)) continue
  if (!/^[A-Za-z0-9]+([_-][A-Za-z0-9]+)*$/.test(agent)) {
    console.log(`  skipped (agent name is not a plain slug): ${path.join(src, file)}`)
    skipped++
    continue
  }
  for (const note of notes) console.log(`  ${file}: ${note}`)
  const target = path.join(dest, `${agent}.md`)
  if (root && isSymlink(target)) {
    console.log(`  target is a symlink - skipped: ${target}`)
    continue
  }
  if (fs.existsSync(target)) { // follows a symlink: a config dir managed by a dotfiles tool links its files
    if (!fs.statSync(target).isFile()) {
      console.log(`  exists and is not a file - skipped: ${target}`)
      continue
    }
    if (!fs.readFileSync(target, 'utf8').includes(MARK)) {
      console.log(`  exists, not generated by the harness - skipped: ${target}`)
      continue
    }
  }
  fs.writeFileSync(target, text, root ? { flag: NOFOLLOW } : undefined)
  written.add(`${agent}.md`)
  converted++
}
for (const file of fs.readdirSync(dest).filter(f => f.endsWith('.md') && !written.has(f))) {
  const stale = path.join(dest, file)
  if (GRAPH_AGENTS.has(path.basename(file, '.md')) || !generated(stale)) continue // isFile: never a symlink or a directory
  fs.unlinkSync(stale)
  console.log(`  removed, no longer produced by this run: ${stale}`)
}
console.log(`agents converted: ${converted}${skipped ? `, skipped: ${skipped}` : ''} (at ${dest})`)

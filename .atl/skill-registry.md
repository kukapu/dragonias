# Skill Registry

Generated/verified during `sdd-init` for `dragonias`.

**Delegator use only.** Any agent that launches sub-agents reads this registry to resolve compact rules, then injects them directly into sub-agent prompts. Sub-agents do NOT read this registry or individual SKILL.md files.

See `_shared/skill-resolver.md` for the full resolution protocol.

## User Skills

| Trigger | Skill | Path |
|---------|-------|------|
| When creating a pull request, opening a PR, or preparing changes for review. | branch-pr | /home/kukapu/.claude/skills/branch-pr/SKILL.md |
| When creating a GitHub issue, reporting a bug, or requesting a feature. | issue-creation | /home/kukapu/.claude/skills/issue-creation/SKILL.md |
| When writing Go tests, using teatest, or adding test coverage. | go-testing | /home/kukapu/.claude/skills/go-testing/SKILL.md |
| When user says "judgment day", "judgment-day", "review adversarial", "dual review", "doble review", "juzgar", "que lo juzguen". | judgment-day | /home/kukapu/.claude/skills/judgment-day/SKILL.md |
| When user asks to create a new skill, add agent instructions, or document patterns for AI. | skill-creator | /home/kukapu/.claude/skills/skill-creator/SKILL.md |

## Compact Rules

Pre-digested rules per skill. Delegators copy matching blocks into sub-agent prompts as `## Project Standards (auto-resolved)`.

### branch-pr
- Every PR MUST link an approved issue; blank PRs without linkage are blocked.
- Add exactly one `type:*` label and keep it aligned with the conventional commit type.
- Branch names must match `type/description` using lowercase `a-z0-9._-` only.
- Use conventional commits only; never add `Co-Authored-By` trailers.
- PR body must include linked issue, PR type, summary bullets, file changes table, and test plan.
- Run `shellcheck` on modified scripts before pushing when shell scripts are touched.

### issue-creation
- Search for duplicates before opening a new issue.
- Use the correct GitHub template; blank issues are disabled.
- New issues get `status:needs-review`; PR work starts only after `status:approved`.
- Questions belong in Discussions, not Issues.
- Fill every required field with reproducible steps, expected vs actual behavior, and environment details.
- Use conventional-commit style titles like `fix(scope): ...` or `feat(scope): ...`.

### go-testing
- Prefer table-driven tests for pure logic and multiple input/output cases.
- Test Bubbletea state transitions by calling `Model.Update()` directly.
- Use `teatest.NewTestModel()` for full interactive TUI flows.
- Use golden files for stable view/output assertions.
- Mock side effects, use `t.TempDir()` for file operations, and cover both success and error paths.
- Skip slow real-command integration tests behind `--short` when appropriate.

### judgment-day
- Load matching compact rules from the skill registry before launching judges.
- Run TWO blind judges in parallel; neither judge sees the other’s output.
- Classify findings as `CRITICAL`, `WARNING (real)`, `WARNING (theoretical)`, or `SUGGESTION`.
- Only confirmed CRITICALs and real WARNINGs block approval; theoretical warnings are INFO only.
- Fix confirmed issues surgically, then re-judge in parallel; ask the user before continuing past 2 fix iterations.
- If no registry exists, warn that review will run without project-specific standards.

### skill-creator
- Create a skill only for reusable, non-trivial patterns or workflows.
- Use `skills/{skill-name}/SKILL.md` with complete frontmatter and trigger text in the description.
- Keep critical patterns explicit, code examples minimal, and commands copy-pasteable.
- Put templates/schemas in `assets/` and local doc pointers in `references/`.
- Do not add keyword sections, troubleshooting sprawl, or external URLs in references.
- Register the new skill in `AGENTS.md` after creation.

## Project Conventions

| File | Path | Notes |
|------|------|-------|
| — | — | No project-level convention files found in the repository root at init time. |

Read the convention files listed above for project-specific patterns and rules. All referenced paths have been extracted — no need to read index files to discover more.

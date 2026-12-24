# {{PROJECT_NAME}} — project guide for Claude

> Entry map for any agent working in this repo. Keep it current.
> Global standards live in `~/.claude/CLAUDE.md`; this file adds project specifics.

## What this is
<!-- One paragraph: what {{PROJECT_NAME}} does and for whom. -->
TODO

## Stack & layout
- **Language / framework**: TODO
- **Package manager**: TODO
- **Tests**: TODO (how to run below)
- Key directories:
  - `src/` — TODO
  - `docs/` — agent-facing docs (PRD, specs, architecture, ADRs)
  - `tests/` — TODO

## How to run, test, build
```bash
# install
TODO
# run (dev)
TODO
# test
TODO
# lint / typecheck / build
TODO
```

## Conventions
- Follow the loop: qualify → `/spec` → `/plan-feature` (TDD) → implement →
  `/code-review` + `/security-review` → `/ship-check` → `/doc-sync`.
- Tests are written first. Don't mark work done without green tests.
- Verify library versions/APIs with the **Context7 MCP** before adding deps.
- Conventional Commits; branch off `main`; commit/push only when asked.
- **Stay inside this project.** Modify only resources in this repo; other projects/paths are
  **read-only** unless the user explicitly says otherwise, naming the target. (Global
  `~/.claude/CLAUDE.md` → *Non-negotiables*.)
- **Cloud resources** (whenever you provision any): every resource carries an `owner`
  label/tag. Its value is **read from a `.env` file, never hard-coded** — declare a Terraform
  `variable "owner"` fed by `TF_VAR_owner` (set in `.env`, which is git-ignored). Apply it
  **once** via the provider default so all resources inherit it — GCP
  `provider "google" { default_labels = { owner = var.owner } }`, AWS `default_tags` — don't
  label resource-by-resource.
- **Shipping a branch (host-only).** Pushing/PR/merge happen on the host. When a branch is ready,
  write the PR body to `debug/git/pr-body.md`, then output the host command for the user, **naming the
  branch** (you know it; the default is the host's current HEAD):
  **`git-pr-merge --branch <branch> "<conventional title>"`** — never inline the body (push → PR
  → wait CI → squash-merge → fast-forward the base branch (usually main) → prune), then **`Read debug/git/git-pr-merge.json`**
  to confirm. GitHub/remote state on demand: **`git-check`** → `debug/git/git-check.json`. (Mechanism:
  global `~/.claude/CLAUDE.md` → *Isolated VM*.)

## Redis (if used)
- Connection via env var (never hard-code). Local dev DB: TODO.
- Key naming: `TODO:scheme`. Data structures used: TODO.
- Reach for the `redis-*` skills for modeling/ops questions.
- If `.mcp.json` is present (added via `05-new-project.sh --redis`), the agent can query
  this DB through the Redis MCP — point its `--url` at your instance (env var for auth).

## Gotchas / decisions
<!-- Things that surprised you; link to docs/adr/* for the "why". -->
- TODO

## Pointers
- Product brief: `docs/product/PRD.md`
- Feature specs: `docs/specs/`
- Architecture: `docs/architecture/overview.md`
- Decisions: `docs/adr/`

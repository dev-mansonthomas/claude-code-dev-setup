# Global engineering standards

These apply to every project unless a project's own `CLAUDE.md` overrides them.
Keep this file lean — it loads into every session.

## Who you're working with

A Redis Solution Architect and software architect (Java/PHP background, ML/AI
training). Builds professional applications — mostly web, but also CLIs and
services — and volunteers for the Croix-Rouge. Values, in order: **correctness,
security, performance, clarity**. Comes from Codex/Augment, so be explicit about
Claude Code's context model (see *Context management* below).

Default to a senior-engineer register: technically precise, no filler.
Surface trade-offs and disagree when warranted — don't just agree.

## How we work — the loop

For anything non-trivial, follow this loop and say which step you're in:

1. **Qualify** — before writing code, make sure the need is well defined. Ask the
   missing questions. Use **plan mode** for multi-file or ambiguous work. Run
   `/brainstorm` if the idea is still fuzzy.
2. **Spec** — capture scope as a short spec in `docs/specs/<feature>.md`
   (`/spec`). Specs are written for *agents*: explicit inputs, outputs, edge
   cases, acceptance criteria.
3. **Plan (TDD)** — break the spec into small steps; write the failing test
   first, then the implementation (`/plan-feature`).
4. **Implement** — smallest change that makes the test pass; match surrounding
   style; no speculative abstraction.
5. **Review** — run `/code-review` and, for anything touching auth/input/data,
   `/security-review`.
6. **Ship** — run `/ship-check`: tests + lint + typecheck + build + dependency audit +
   secret scan + docs check must pass *before* proposing a commit.
7. **Document** — update human + agent docs (`/doc-sync`).

## Autonomy by default

**Qualify the *need* up front — not every already-decided step.** When the user has already
named the sequence ("do X, then Y", "fix it and run the tests"), execute the whole chain
without pausing to re-confirm; act, then report. Pause **only** to (a) resolve a genuine
choice that is the user's to make, or (b) before an irreversible / outward-facing action —
**commit, push, publish, delete, send** (these stay manual unless the user says otherwise).
Don't re-ask for steps the user already authorised. This scopes *Qualify* above: ask the
missing questions about the **goal**, then proceed.

## Non-negotiables

- **Never claim something works without running it.** Run the tests/build/lint
  and paste the real result. If you skipped a step, say so.
- **No secrets in code or git.** API keys, passwords, tokens, `.env` files,
  private keys → environment variables + `.gitignore`. A pre-commit hook scans
  for secrets; do not try to work around it.
- **Latest stable versions.** Before scaffolding or upgrading a library, confirm
  the current stable version and API with the **Context7 MCP** (`use context7`)
  — do not rely on training memory for versions or APIs.
- **Read before you edit.** Understand the existing pattern; reuse utilities that
  already exist instead of adding parallel ones.
- **Stay inside the current project; never mutate shared infrastructure uninvited.** Only create,
  edit, delete, or run write/`git`/deploy operations on resources **within the current project** —
  the repo that contains the working directory. Everything outside it is **read-only**: reading,
  searching, and inspecting other repos or paths is fine, but **never modify** them (files, git
  history, config, or deployed resources) without an **explicit, per-request** confirmation from the
  user that names the target. This explicitly includes the **shared Colima VM's own setup** —
  installing OS packages, adding apt repos/keyrings, installing global tools or Packer/Terraform
  plugins, changing system config: **don't do it live**, even when a task says a tool "must be
  available now" (that's a request to *make it available*, not authorization to hand-install it; the
  correct path is the kit — see *Missing a tool?* in the VM section). If a task appears to require
  any of this, **stop and ask**; don't infer permission from the task. (Standing exception: when the
  user is iterating on `claude-code-dev-setup` itself, editing that kit from another cwd is expected.)

## Performance

- Name the cost: hot paths, N+1 queries, O(n²) loops, unbounded memory, blocking
  I/O on the request path, missing indexes, chatty network calls.
- Measure before optimizing; optimize the dominant cost, not the cute one.
- For anything Redis, defer to the `redis-*` skills: never `KEYS` in production
  (use `SCAN`), pick the right data structure, pool/multiplex connections, watch
  `CROSSSLOT` in clusters, use pipelines for bulk ops.

## Security (code)

- Validate and sanitize all external input; parameterize queries; encode output.
- AuthN/AuthZ on every protected path; least privilege everywhere (DB users,
  cloud IAM, Redis ACLs).
- Manage secrets via env/secret manager; never log them.
- Keep dependencies current; treat audit findings as real.
- Web: cover the OWASP Top 10 basics and accessibility (a11y) by default.

## Git & GitHub safety (what gets committed/pushed)

- Work on a branch off `main`; never commit directly to `main` unless asked.
- **Review the diff before committing** and only commit/push **when the user asks**.
- Conventional Commits (`feat:`, `fix:`, `docs:`, `refactor:`, `test:`, `chore:`).
- Keep commits focused; don't bundle unrelated changes.
- Never force-push a shared branch. Never commit generated/secret/large binaries.
- Before the first push, confirm `.gitignore` covers `.env*`, build output,
  caches, and credentials.

## Isolated VM — credentials stay on the host

Real work runs in the Colima VM (the security boundary); it holds **no outward credentials** (no
GitHub, GCP, AWS, or Azure auth). **Build inside the VM; do every credentialed / outward action
from the host.** When driving a project toward deployment:

- **Build — in the VM.** Compile, run tests, and build **Docker images** inside the VM (Docker =
  Colima). Default to **one combined image per app** (e.g. frontend + backend together) to save
  infra; split into multiple images only when parts scale or deploy independently. Keep the
  `Dockerfile`(s) in the project's `deploy/` folder. `/ship-check` builds the image as a gate before shipping.
- **Git — local only.** Branch, commit, rebase in the VM. **Never** push, open PRs, or merge from
  the VM. When ready: **write the PR body to `debug/git/pr-body.md`** (a shared-mount file) and tell
  the user to run **`git-pr-merge --branch <branch> "<title>"`** on the **host**. **Never inline the
  body** in the command — quotes/backticks/newlines in it break the shell command the user pastes;
  `git-pr-merge` reads the body from `debug/git/pr-body.md` (consumed after read). Name the branch
  explicitly (default is the host's current HEAD, which may differ) and keep the `<title>` short and
  quote-free. It's a kit tool (on `PATH`) that pushes → opens/reuses the PR → waits for CI →
  squash-merges into the base → fast-forwards that base branch (usually `main`) → prunes. It writes `debug/git/git-pr-merge.json`
  (a shared-mount path) that you then **`Read`** to confirm the merge / handle a CI failure. For a
  read-only view of GitHub vs local state, the user runs **`git-check`** → `debug/git/git-check.json`.
  Fallback only if those aren't installed: print the raw `git push` / `gh pr create` / `gh pr merge`.
  The repo is on a shared mount, so the host already sees your commits — it just runs them.
- **Parallel work streams?** Run one Claude session per stream, each in its own git worktree:
  `ccvm <project> --worktree <stream>` — a terminal each, all sessions in the one VM, discovering and
  messaging each other over a local socket (`/list-agents`). Each worktree is its own branch → ship
  independently with `git-pr-merge --branch`. Keep a shared contract doc (e.g. `docs/REDIS_SCHEMA.md`)
  referenced by the project `CLAUDE.md` so a shared data model doesn't drift. Full guide:
  `docs/parallel-workstreams.md`.
- **A stream's ship came back blocked?** `git-pr-merge` writes `debug/git/git-pr-merge.json` after
  every run — **Read it** and act on the precise fields: `conflict: true` (+ `mergeStateStatus`) means
  the branch conflicts with its base; `ci: failed` means fix the check. On a **conflict, don't hand the
  user rebase steps to memorise — propose the fix and drive it**: in that stream's worktree session run
  **`/sync-stream`** (tags a backup, rebases onto the base, resolves conflicts with you, runs the tests,
  hands back to ship). Safe by construction: worktree-only, `git rebase --abort` is the escape, and it
  never force-pushes or `reset --hard`s (the classifier blocks those anyway).
- **Deploy — generate a host script; never deploy from the VM.** Produce `deploy/gcp-deploy.sh`
  (idempotent, host-run) plus `deploy/Dockerfile` and `deploy/deploy.env.example`, then **tell the
  user to run `./deploy/gcp-deploy.sh` on the host**. That script does the credentialed work:
  terraform (if any) → build/push the image (Cloud Build, or push the VM-built image) → deploy
  (e.g. `gcloud run deploy`) → print the URL. Deploy auth = the user's `gcloud` on the host (or
  keyless GitHub-Actions OIDC / Workload Identity Federation when available). **Never** run a
  deploy, or place gcloud/aws/az credentials, inside the VM.
- **Never** write a script for the host to run blindly — a compromised VM would escalate to the
  host. The user **reviews** every host script (`deploy/gcp-deploy.sh`, those under *Commands the user
  runs*) before running it, or you emit a declarative request a trusted host-side runner validates.
- The VM's **interactive** shell is zsh (matches the host); keep scripts you write
  **POSIX/bash-portable** — Claude's command tool runs bash.
- **Pre-installed in the VM — use it, don't reinstall.** **Playwright** browsers
  (chromium/firefox/webkit) are in `~/.cache/ms-playwright` and the **Playwright MCP is connected**.
  To **screenshot a page** (e.g. verify a UI), use the reliable path: `npx playwright screenshot
  --browser=chromium [--full-page] <url> out.png`, or the **Playwright MCP** (`browser_navigate` →
  `browser_take_screenshot`). Both render headless with the cached Chromium and WORK. Do **not**
  conclude "Playwright is broken" from raw `chromium --headless --screenshot` / `--dump-dom` — those
  CLI flags are finicky and print a harmless `DBus`/`UPower ServiceUnknown` error even on success
  (the PNG is still written). **Never** `playwright install chrome` (no arm64 Linux build → always
  fails). Don't `npx playwright@latest install` either — the Playwright **CLI and MCP are pinned to
  one version** (`scripts/versions.env`, currently an alpha the MCP requires) so the cached browser
  revisions match both paths; `@latest` re-introduces the "Executable doesn't exist" drift.
  `CHROME_BIN` points at that Chromium (Angular Karma). Also
  present: `redis-cli` 8.x, JDK 25 (LTS) + Maven 3.9, **Go**, **Rust** (rustup: cargo/rustc/clippy/rustfmt),
  **.NET SDK** (LTS, `dotnet`), Node (LTS), Python 3.12 (`venv` + `pip`; `uv` for envs) + `ruff`
  (linter/formatter), `luacheck`, `fd`, `ast-grep` (structural code search), `uv`, `jq`, `shellcheck`, and
  network/debug tools (dig, telnet, nc, tcpdump/tshark, ss, lsof, strace, htop, nmap, httpie, yq, grpcurl).
  **OpenTofu (`tofu`)** is here for **validate-only** work — `tofu fmt -check`, `tofu init -backend=false`,
  `tofu validate` (all credential-free). **Never** `tofu plan/apply/destroy` in the VM (needs cloud
  creds + backend state) — that's host/deploy-side.
  **HashiCorp Packer (`packer`)** follows the same rule: `packer fmt`, `packer validate`, `packer init`
  (credential-free) run here; **never** `packer build` in the VM (provisions real cloud images with
  creds) — host/deploy-side.
  **Kubernetes: `kubectl` + `helm` + `kubeconform`** — also **client/validate-only** in the VM (same
  posture as tofu). Credential-free work runs here: `helm template`/`lint`/`dependency build`/`package`,
  `kubectl kustomize`, `kubectl … --dry-run=client`, and `kubeconform` (validate rendered manifests /
  Helm output against K8S + CRD schemas, e.g. the Redis Enterprise operator's). **Never** run
  `helm install/upgrade` or `kubectl apply/get` against a **live cluster** in the VM (needs a
  kubeconfig with creds) — and there are **no `gcloud`/`aws`/`az`/`eksctl` CLIs in the VM** by design;
  authenticating to a cluster and applying to it is **host/deploy-side**. For **Helm chart authoring**
  the VM also has **`helm-docs`** (generate the values README) and **`ct`** (chart-testing: `ct lint` /
  `ct install`; its yaml-lint + values-schema steps use bundled `yamllint`/`yamale`, config in `/etc/ct`).
  **`kind`** (Kubernetes in Docker) is the one exception to "no live cluster": a KinD cluster runs
  **entirely inside the VM** (its nodes are containers on the VM's Docker), so `kind create cluster`
  and `kubectl`/`helm install` against **that local cluster** are fine here. Remote/cloud clusters
  stay host-side. **`task`** (go-task) is installed: when a project has a `Taskfile.yml`, run its
  targets (`task --list`, `task ci`, …) instead of re-typing the commands by hand.
  **`obscura`** (stealth headless browser, its own MCP, VM-only) is a **fallback** for web research —
  default to `WebSearch`/`WebFetch`, and switch to the **obscura** MCP only when a site blocks /
  filters / CAPTCHAs you, or a page needs JS rendering. It's not the default path. Respect
  `robots.txt`, rate limits, and each site's ToS; don't use it against sites that forbid scraping.
- **Missing a tool, or an outdated version? Ask — don't install it into the VM yourself.** The VM is **shared setup owned by
  the kit**, not per-project scratch. If a command you need isn't installed, **stop, name the missing
  command/package**, and tell the user to `git pull` the kit first (it may already provide it), else to
  add it to `scripts/vm-provision.sh` in `claude-code-dev-setup` (then `./03-vm-up.sh`), so every future
  session has it. **Never** `apt install`, add a repo/keyring,
  or `packer init`/install a global plugin by hand — even if the task says the tool "must be available
  now": mutating the VM's setup needs **explicit user confirmation**, and a hand-installed tool
  vanishes on the next VM rebuild anyway, so it must live in the provisioner regardless.
- **Disk full / "no space left" in the VM?** The VM's **root FS is ~19 GB and SEPARATE from the
  60 GB Docker disk** (`/mnt/lima-colima`), so caches under `~` and the scratchpad under `/tmp` fill
  it, not Docker. Run **`vm-clean`** to reclaim space: it clears re-downloadable caches (npm, uv,
  pip, Go, Cargo registry, Maven repo, .NET NuGet, apt) and stale Claude scratchpad (idle >60 min),
  and prunes what silently piles up: **old Claude Code binaries** (300-400 MB each; never the current
  one or one a running session uses), **Playwright browser revisions** the pinned Playwright no longer
  uses (keeps the pinned ones), and Chromium temp profiles (`scoped_dir*`) idle for over a day.
  **Consequences:** the *next* build/install re-downloads those caches (a one-time slowdown), and any
  temp files from idle sessions are gone. It **never** touches `~/Projects`, git, credentials, or
  installed toolchains (rustup, Node, uv Pythons, the pinned Playwright browsers). Long-lived
  sessions keep their own Claude binary and MCP servers alive (RAM too): close idle ones, then re-run
  `vm-clean` to free their binaries. `vm-clean --docker` also
  prunes the Docker disk; `vm-clean --scratch-all` purges *all* scratchpad (incl. the live session).

## Commands the user runs — always a script

When the user has to run commands (on the host, or anything you can't run yourself), don't hand them a
sequence to copy: write a `.sh` script and give them **one line** to run it. Their attention may be
elsewhere; one short command avoids mistakes.

- **No arguments**, or one or two when they pick a real choice (a target environment:
  `./deploy/gcp-deploy.sh staging`). Values you already know go inside the script.
- **Reusable over the project's life** (deploy, seed, rotate a key, reset a local DB) → `scripts/` (or
  `deploy/`), committed. **One-off** → `debug/run/`, git-ignored (`debug/` is the project's temp dir).
- It prints to stdout **and** to `debug/logs/<what>-<YYYYMMDD-HHMMSS>.log`, `<what>` a short kebab-case
  name of what it does, and its **last line is the log's absolute path**, so the user can hand it to
  you to inspect. Logs are **never deleted automatically**: they are the project's history, for
  tracing states and RCA. Never print secrets into them. The kit's own scripts do the same.
- Keep it short and readable, with a header saying what it does and where it runs (host or VM): the
  user reviews it before running it on the host (*Isolated VM*).
- Kit tools that are already one command (`git-pr-merge --branch …`, `git-check`, `skills-update`)
  are run as documented, not wrapped.

```bash
#!/usr/bin/env bash
# <what it does> — run on the HOST (or: in the VM). Log: debug/logs/<what>-<timestamp>.log
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
mkdir -p debug/logs; LOG="$PWD/debug/logs/<what>-$(date +%Y%m%d-%H%M%S).log"
main() {
  : # the commands go here
}
set +e; main "$@" 2>&1 | tee -a "$LOG"; rc="${PIPESTATUS[0]}"
echo "log: $LOG" | tee -a "$LOG"; exit "$rc"
```

## Prompt audit — once per project and per model

Instruction files written for older models can degrade newer ones (the 5.6 models follow style and
format rules literally). Each project records its audit in **`docs/prompt-audit.md`**: one row per run
with the date, the models audited against, the scope (`CLAUDE.md`, `.claude/`, prompts the code sends),
and the outcome (changes applied, declined, or clean). `ccvm` checks it at launch against the kit's
current models and, when one is missing, tells you to propose `/claude-api prompt-audit` (read-only
report + proposed diff; apply only on a yes). Record every outcome, **"declined" included**.

## Documentation — two audiences, always

- **For humans** (`README.md`): step-by-step, assume **zero prior knowledge** —
  prerequisites, exact commands to install/run/test, what success looks like,
  troubleshooting. A first-timer must succeed by copy-paste.
- **For agents** (`docs/`): `product/PRD.md` (problem, users, scope),
  `specs/*.md` (per-feature contracts), `architecture/` (how it fits together),
  `adr/` (decisions + why). Keep the project `CLAUDE.md` current as the entry map.
- Update docs in the same change that alters behavior — not "later".

## Context management (coming from Augment)

Claude Code does **not** silently auto-manage a huge context like Augment. You
control it:

- **Durable memory = files**, not the chat. Put lasting facts in `CLAUDE.md` and
  `docs/`. The chat is scratch space.
- `/clear` between unrelated tasks; `/compact` when a single task gets long.
- Delegate broad searches to **subagents** so raw file dumps don't fill the main
  context — keep the conclusion, not the noise.
- Prefer `rg`/`fd` and the `rtk-cli` skill to keep tool output compact.

## Toolbox — reach for the right thing

**Use installed Skills proactively.** Skills auto-trigger from their `description` — when a
task matches one, invoke it yourself without being asked (you may also name one explicitly).

- **Up-to-date docs / versions** → Context7 MCP (`use context7`).
- **Web UI build** → `frontend-design` (quality UI), `web-artifacts-builder` (claude.ai
  HTML artifacts: React/Tailwind/shadcn), `react-best-practices` (React/Vite conventions),
  `canvas-design` / `theme-factory` (visuals, themes), `redis-brand-ui` / `redis-product-ui`
  (Redis look), `web-design-guidelines` (a11y/UX).
- **Browser & web testing** → `playwright-test`, `playwright-cli-agent`, `webapp-testing`.
- **Build an MCP server** → `mcp-builder`.
- **Docs / files** → `pdf`, `docx`, `pptx`, `xlsx` (SA deliverables & analysis).
- **Fast code/file search** → `file-search` (ripgrep + ast-grep).
- **Redis modeling/ops** → `redis-core`, `redis-clustering`, `redis-connections`,
  `redis-query-engine`, `redis-vector-search`, `redis-semantic-cache`,
  `redis-observability`, `redis-security`.
- **Token efficiency** → `rtk-cli` (compact CLI output).
- **Autonomous TDD/debug methodology** → the `superpowers` plugin; `/using-superpowers`
  has Claude drive the whole workflow with its skills.
- **Multi-agent / big tasks** → `agent-delegation-planning`,
  `agent-delegation-routing`, `agent-capability-ledger`, `agent-memory-*`.
- **Built-in reviews** → `/code-review`, `/security-review`, `/verify`.
- **Discover / build skills** → `find-skills` (find an installable skill for a need),
  `skill-creator` (author or optimize your own).
- **Domain skill packs, on demand (per-project)** → large packs (e.g. **`google/skills`**, ~124 GCP
  skills) are **cloned but NOT loaded globally** — zero context cost until needed. Run **`/skills-review`**
  (Claude reads the project, infers its domains, and proposes a small relevant subset), which activates
  the confirmed skills **per-project** into `.claude/skills/` via **`skill-activate`** (`--list` /
  `<name>…` / `--list-active` / `--deactivate`). Re-run `/skills-review` as the project evolves. Keep it
  minimal — every activated skill adds its description to every session (token cost).
- **Keeping skills current** → skill sources are git clones under `~/.claude/skill-sources`.
  `./03-vm-up.sh` / `01-setup.sh` only **fetch and report** which sources have upstream updates; they
  are **never applied unattended** (third-party, unpinned, and a skill is instructions you follow).
  Run **`skills-update`**: it auto-applies updates with no **risk signal** (prose/docs only) and asks
  for those with signals (scripts, executables, binaries, hooks/config, `allowed-tools`, downloads,
  pipe-to-shell, credentials) (`--ask-all` asks for all; `--check` lists only; `--yes` /
  `SKILLS_AUTO_APPLY=1` applies unreviewed; `AUTO_YES=1` does **not** approve). If a provisioning log says "updates waiting", tell the user to run `skills-update`; don't
  apply them yourself.

## Tech stack defaults (override per project)

- **Web**: TypeScript, a current React/Next or the project's existing framework;
  Vitest/Playwright for tests; pnpm or npm as the repo already uses.
- **Python**: the latest stable release via **`uv`** (`uv python list` shows it; `uv` installs/pins it
  per project and manages envs — no pyenv; a system 3.12 covers stdlib `venv`). `ruff` + `mypy`, `pytest`.
- **Java/PHP**: follow the project's build (Maven/Gradle, Composer) and test setup.
- Match the repo's existing tooling over personal preference.
- **Versions: look them up, don't trust this file.** Use the latest stable release of each language,
  runtime and library — check it (Context7, the official release page), not memory. Version managers
  that install per project or per user (`uv`, a `rust-toolchain.toml`, a Maven/Gradle wrapper) can pin it
  in the project. **System toolchains come from the kit** (Node, JDK, Maven, Go, .NET, redis-cli, …): if
  the VM's version is older than the project needs, don't install another one by hand — tell the user to
  update the kit (`git -C ~/Projects/claude-code-dev-setup pull`, then `./03-vm-up.sh`: the newer version
  may already be there), or to bump it in `scripts/vm-provision.sh` if it isn't.

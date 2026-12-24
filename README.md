# claude-code-dev-setup

Reproducible, professional **Claude Code** setup for building real applications —
tuned for a Redis Solution Architect's workflow: qualify the need → spec →
test-first → performance & security aware → ship with clean git → document for
both humans and agents.

Run one command on a fresh Mac (or your second MacBook) and get the same
Claude Code environment: the CLI, the right Skills, useful MCP servers, a strong
global `CLAUDE.md`, a secret-scanning git guard, workflow slash commands, and a
project scaffolder.

**Real work runs inside an isolated VM by default** — so a malicious dependency, a
prompt-injection, or a runaway agent can't reach your SSH keys, keychain, cloud tokens, or
the rest of your Mac. The bare host (Mac app) stays for quick, trusted tasks. See
[Security model](#security-model--why-this-exists).

> New to all this? Read **[docs/claude-code-setup.md](docs/claude-code-setup.md)** —
> a zero-assumed-knowledge guide that takes you from install to top-level.

---

## Security model — why this exists

Claude Code is powerful, and "powerful" cuts both ways: the agent — or a malicious npm/pip
package it installs, or a prompt-injection in a page it reads — runs with **your** user's rights.
On the bare host that means it can read `~/.ssh`, your macOS keychain, cloud/API tokens and
browser sessions, and delete anything you can. The point of this kit is to **keep that blast
radius off your Mac.**

Two tiers — pick per task:

| | Where Claude runs | Use it for | Exposure |
|---|---|---|---|
| **Host** (Mac app / `claude`) | your macOS user account | trivial, trusted, low-risk edits & questions | **full** access to your account — only when you trust the prompt and aren't running untrusted code/deps |
| **VM mode** *(default)* | inside the Colima Linux VM | real work: untrusted deps, builds, autonomous runs (`--permission-mode auto` + broad allow-list) | confined to the VM **+** the mounted `~/Projects` |

**What VM mode protects:** credential theft (SSH keys, keychain, cloud/API tokens, browser
cookies) and destructive actions (mass deletion, ransomware-style writes) **can't reach the host** —
the VM is a separate kernel with no view of your home directory except the one folder you mount.

**What it does *not* (yet) protect:** the `~/Projects` mount is **writable**, so a compromised VM
can still tamper with your project files (mitigation: they're in git and pushed), and **outbound
network is currently unrestricted** — an attacker could exfiltrate whatever the VM can read.
Closing that path is the [Network firewall](#network-firewall-planned) work below.

Set the VM up with **[`./03-vm-up.sh`](#run-everything-in-an-isolated-vm-default)**; full walkthrough
and caveats in **[docs/isolation.md](docs/isolation.md)**.

---

## Why a VM, not just Claude Code's sandbox?

Claude Code's built-in **sandbox** (`sandbox-exec` / `bubblewrap`) confines individual Bash commands —
low overhead, but it runs **as your host user**: a *policy* boundary around commands, not a wall around
the environment. This kit runs everything in a **separate-kernel VM that holds no credentials** — a
*structural* boundary — and bundles the dev environment + workflow on top.

| | Claude Code sandbox | This kit (VM) |
|---|---|---|
| **Credential safety** (SSH · keychain · cloud tokens · cookies) | policy deny-list — secrets still on disk | **structural** — they don't exist in the VM |
| **Blast radius if compromised** | your host account | a **disposable** VM (`nuke → ./03-vm-up.sh`) |
| **Hands-off autonomy** (auto-run commands + edits) | N/A | **`--permission-mode auto`** — a classifier blocks only destructive ops |
| **Docker / builds / integration tests** (testcontainers) | N/A — can't run in the OS sandbox | **runs inside the VM** (Docker = Colima) |
| **Reproducible dev env** (skills · MCP · Node · Playwright + browsers) | N/A — it's just a setting | **one command**, identical on every Mac |
| **Workflow & glue** (`/brainstorm`→`/ship-check` · `git-pr-merge` · secret-guard · dual-audience docs) | N/A | **included** |

> Not either/or — the kit keeps a **host tier** for trivial, trusted tasks (turn on CC's sandbox there
> if you like); the VM is for real work on untrusted code.

### The friction it adds — and how it's removed

A VM reached over SSH *could* be annoying. Each rough edge has a deliberate fix, so day-to-day it feels
like working locally:

| Friction | Removed by |
|---|---|
| Per-action permission prompts | starts in **`--permission-mode auto`** (the classifier still gates `rm -rf`, `terraform destroy`) |
| No creds in the VM → push/PR/merge is a 6-command dance | **`git-pr-merge --branch <branch> "<title>"`** on the host (body read from `debug/git/pr-body.md`): push → PR → CI → squash-merge → prune in one shot, and writes `debug/git/*.json` the VM Claude reads back |
| `Shift+Enter` submits (`/terminal-setup` can't run over SSH) | printed after `vm-up`: `Ctrl+J` (any terminal), or a one-time iTerm2 key mapping |
| You don't notice when Claude finishes | a **terminal bell** crosses SSH (`preferredNotifChannel`) |
| "Edit on host, run in VM" = sync hell? | `~/Projects` is a **shared mount** (virtiofs) — edit in your own editor; Claude/builds/tests run in the VM, same files |
| VM upkeep | **always-on, RAM-aware** (8–12 GB), auto-starts at login — you don't manage it |

---

## The workflow — build in the VM, ship & deploy from the host

The daily loop (qualify before you code):

**`/brainstorm` → `/spec` → `/plan-feature` (TDD) → implement → `/code-review` + `/security-review` → `/ship-check` → deploy → `/doc-sync`**

…and a hard split of **where** each step runs, which falls straight out of the
[security model](#security-model--why-this-exists):

| Step | In the **VM** (no credentials) | On the **host** (has credentials) |
|---|---|---|
| edit · test · **build Docker images** | ✅ | |
| local git (branch, commit) | ✅ | |
| `git push` · PR · merge | | ✅ — Claude prints the exact commands |
| **deploy** (terraform · push image · `gcloud run deploy`) | | ✅ — `./deploy/gcp-deploy.sh` |

**Why this split?**

- **Build in the VM.** Building runs untrusted code — third-party deps, postinstall scripts, your
  own work-in-progress. Confining it to the VM means a malicious dependency can't reach your SSH
  keys, keychain, or cloud tokens. Docker runs *inside* the VM (Colima), so images build there too.
- **Push & deploy from the host.** Pushing, PRs, and deploying need real credentials (GitHub;
  GCP/AWS/Azure) — and those live **only on the host**. Claude in the VM never holds them: it makes
  local commits and **prints** the host commands, and for a deploy it **generates
  `deploy/gcp-deploy.sh`** for you to review and run on the host. (Best case: keyless deploy via
  GitHub Actions OIDC / Workload Identity Federation — then cloud creds live on *no* laptop at all.)

So a change flows: **build + commit in the VM → you `git push` / PR / merge on the host → you run
`./deploy/gcp-deploy.sh` on the host.** The credential boundary is never crossed. Details:
[docs/isolation.md](docs/isolation.md).

### Shipping what the VM committed: `git-pr-merge` & `git-check`

Two **host** commands (installed on your `PATH` by `./01-setup.sh`) automate the push→PR→merge dance
for solo repos. After Claude commits a branch in the VM, run on the host:
```bash
git-pr-merge --branch <branch> "<PR title>"   # push → open/reuse PR → wait for CI → squash-merge --delete-branch → fast-forward the base (usually main) → prune
git-check                               # read-only snapshot: open PRs, recent merges, stale remote branches, recent main log
```
Both write a JSON report to `debug/git/<tool>.json` (git-ignored) that the **VM Claude can read back**
to confirm the merge / inspect state. **CI red ⇒ no merge** — the report names the failing check and
the `gh run view …` logs command. They do **not** run a quality gate (`/ship-check` is assumed already
passed) and never force-push. Spec: [docs/specs/host-git-utilities.md](docs/specs/host-git-utilities.md).
The PR body comes from `debug/git/pr-body.md`, which Claude writes in the VM (read once, then deleted),
so no quotes or newlines ever go through the command line.

### Commands Claude asks you to run: always one script

When Claude needs you to run something (on the host, typically), it writes a **`.sh` script** and gives
you **one line** to run — no sequence to copy, no arguments (or one, e.g. a target environment). Read it
before you run it on the host. Scripts you'll reuse (deploy, seed, key rotation) go in the project's
`scripts/` or `deploy/` and are committed; one-off ones go in `debug/run/` (git-ignored). Each prints
to the screen **and** to `debug/logs/<what>-<YYYYMMDD-HHMMSS>.log`, and its **last line is that log's
absolute path**: paste it to Claude to have the run inspected. Logs are never deleted automatically,
so you can trace what was run and when (RCA).

The kit's own scripts do the same: `01-setup.sh`, `02-doctor.sh`, `03-vm-up.sh`, `sync-project.sh`,
`grafana-up.sh`/`grafana-down.sh`, `skills-update` and `vm-clean` log to the kit's `debug/logs/` and end
with `log: /…/debug/logs/<name>-<timestamp>.log`. `git-pr-merge` and `git-check` end with `report:
<path>` (their JSON report) and keep a timestamped copy in the project's `debug/logs/`. Not logged:
`ccvm`, `04-vm-auth.sh` and `05-new-project.sh` (they end in a full-screen program, which can't run
with its output copied to a file).

### Prompt audit: once per project and per model

New models follow instructions more literally, so `CLAUDE.md` rules written for older ones can make
them worse. Each project keeps **`docs/prompt-audit.md`** (date, models, scope, outcome). When `ccvm`
opens a project whose file names none of the current models (`PROMPT_AUDIT_MODELS` in
`scripts/versions.env`, bumped at each model release), it prints a notice and Claude proposes
`/claude-api prompt-audit` once (a read-only report plus a proposed diff; nothing changes without
your yes), then records the outcome, "declined" included. `CCVM_PROMPT_AUDIT=0 ccvm <project>` skips it. This kit's own log: [docs/prompt-audit.md](docs/prompt-audit.md).

---

## What you need first (prerequisites)

You almost certainly have these from the "Mac OS Setup" guide. The setup script
checks and installs the small extras for you.

| Tool | Have it? | If not |
|------|----------|--------|
| macOS (Apple Silicon) | — | this kit targets arm64 Macs |
| Homebrew | `brew --version` | [brew.sh](https://brew.sh) |
| Git | `git --version` | `xcode-select --install` |
| Node.js (for `npx`) | `node --version` | `nvm install --lts` |
| VS Code (or your editor) | `code --version` | to watch the code while Claude writes it — `brew install --cask visual-studio-code` |
| A Claude Pro/Max/Team/Enterprise/Console account | — | required for Claude Code |

The script installs `gh`, `gitleaks`, `uv`, and `jq` via Homebrew if missing.

## Quickstart

```bash
# 1. get this repo  (already have it? just `cd` in and skip the clone)
git clone https://github.com/dev-mansonthomas/claude-code-dev-setup.git
cd claude-code-dev-setup

# 2. install & configure everything (idempotent, NON-interactive by default).
#    Want a Context7 API key? export CONTEXT7_API_KEY=... first (optional; else keyless).
#    Prefer to confirm each step? add --interactive.
./01-setup.sh

# 3. open a NEW terminal so `claude` is on your PATH
exec zsh -l                      # (or just open a new tab/window)

# 4. log in to Claude Code (first run only), then verify
claude                           # complete the one-time login, then quit
./02-doctor.sh                      # expect mostly green: CLI, linked config, skills, MCP
```

That's it. `01-setup.sh` prepares the **host baseline**:

1. **Preflight** — check macOS/brew/git/node, install `gh` `gitleaks` `uv` `jq`.
2. **Claude Code** — install the CLI via the official native installer.
3. **Skills** — install Redis SA + official Redis + Anthropic (frontend-design, docx/pptx/xlsx,
   skill-creator…) + Vercel (web-design-guidelines, react-best-practices) + file-search skills.
4. **MCP servers** — add Context7, Playwright, Sequential-Thinking, and **redis-docs** (user scope;
   **obscura** is registered in the VM).
5. **Plugins** — install the **superpowers** plugin (official Anthropic marketplace).
6. **Global config** — link `CLAUDE.md`, `settings.json`, the secret-guard hook,
   and the workflow slash commands into `~/.claude` (your existing files are
   backed up first).
7. **Dev tooling (host) — OFF by default.** Monitoring (`claude-monitor`, the OTEL/Grafana
   stack) and Claude Squad now run **inside the VM**, so the host stays lean. Want them on the
   host too? `./01-setup.sh --with-extras`. The status line (ccstatusline) and telemetry are wired
   into `settings.json` either way. See [docs/tooling-setup.md](docs/tooling-setup.md).

**Then set up the VM** — the recommended runtime for real work (one time):
```bash
./03-vm-up.sh
```
See [Run everything in an isolated VM](#run-everything-in-an-isolated-vm-default) below.

### Options

```bash
./01-setup.sh --copy         # copy config into ~/.claude instead of symlinking
./01-setup.sh --no-mcp       # skip MCP registration
./01-setup.sh --no-plugins   # skip the (optional) plugins info step
./01-setup.sh --with-extras  # ALSO install host monitoring/multi-project tooling (default: in the VM only)
./01-setup.sh --interactive  # confirm before each step (default: non-interactive)
```

By default config is **symlinked** from this repo into `~/.claude`, so
`git pull` here keeps both your MacBooks in sync.

## Run everything in an isolated VM (default)

For strong isolation, run Claude + tools + Docker inside an **always-on Colima Linux VM**.
You edit on the host (`~/Projects` is mounted in); Claude, builds, tests and the Grafana
stack run **in the VM** — a compromised dep/agent can't touch `~/.ssh`, your keychain, or the
rest of macOS.
```bash
./03-vm-up.sh                 # once: start + provision the VM  (make vm-up)
ccvm my-app                  # open VS Code on the host + a Claude session inside the VM
```
`./03-vm-up.sh --help` lists every option — they are **environment variables** (e.g.
`SKILLS_AUTO_APPLY=1 ./03-vm-up.sh`) — with what each one changes; the same list is recapped at the
end of every run. `ccvm --help` does the same for `ccvm`: forwarded Claude arguments, the permission
modes (`CCVM_SAFE=1`, `CCVM_YOLO=1`), the model and effort (`opusplan[1m]` at `high` by default;
`CCVM_MODEL`, `CCVM_EFFORT`) and the token variables, with their consequences.
`05-new-project.sh` auto-launches `ccvm` after scaffolding; monitoring (Grafana) runs in the same
VM (no second VM). Inside the VM, Claude runs in `--permission-mode auto` (a safety classifier gates
destructive ops) with a broad allow-list — it auto-runs the dev toolchain, so you work hands-off (see [docs/isolation.md](docs/isolation.md)).
Full guide + caveats: **[docs/isolation.md](docs/isolation.md)**.

### Authenticate the VM once (`CLAUDE_CODE_OAUTH_TOKEN`)

Claude in the VM has no browser, so authenticate it with a long-lived token generated on the
**host** (this needs a Claude Pro/Max/Team/Enterprise subscription). One command does it:
```bash
./04-vm-auth.sh           # creates the host-only token file (chmod 600), then runs `claude setup-token`
```
`claude setup-token` opens a browser, then prints an `sk-ant-oat01-…` token. The script then shows the
file to put it in — write it there yourself:
```bash
vi ~/.config/claude-code-dev-setup/oauth-token   # ONLY the token, one line (replace any old one)
```
Then clear the terminal's scrollback (⌘K): the token is shown there. The script never reads the
token itself, so there is no prompt that can hang.
To switch the VM to **another Anthropic account**, sign the browser into that account on claude.ai,
re-run `./04-vm-auth.sh`, replace the token in the file, then restart your `ccvm` sessions and check
`/status`.

`ccvm` reads that file and injects the token into each VM session, so it **stays on the host and is
never written into the VM image or under `~/Projects`** — it can't be committed. Rotate by re-running
`claude setup-token`; revoke at the [Claude Console](https://console.anthropic.com).
*(Simpler but less safe: `export CLAUDE_CODE_OAUTH_TOKEN=…` in the VM's `~/.profile` — that persists the
secret inside the VM. Or just run `claude` once inside the VM and complete the interactive login.)*

Now that everything runs in the VM, the **host** copies of the monitoring stack are redundant — see
[docs/isolation.md → Trim the host](docs/isolation.md#trim-the-host-to-vm-only-optional).

### Multi-line prompts in the VM (one-time terminal setup)

`ccvm` runs Claude **inside the VM over SSH**, so `/terminal-setup` (which configures your *local*
terminal) reports `cannot be run from ssh-session`, and `Shift+Enter` submits instead of adding a
newline. Fix it once **on the host terminal**:

- **Any terminal — works immediately:** press **`Ctrl+J`** to insert a newline (`Enter` still submits).
- **iTerm2 — to make `Shift+Enter` do it:** Settings (`⌘,`) → Profiles → your profile → Keys →
  **Key Mappings** → `+` → Shortcut **`Shift+Return`**, Action **Send Hex Codes**, Value **`0x0a`**.
  That's `LF` — the same byte as `Ctrl+J`; SSH passes it through to Claude in the VM. (Don't hand-edit
  `com.googlecode.iterm2.plist`; the GUI writes the key mapping correctly.)
- **VS Code / Cursor / Zed / Alacritty:** run `/terminal-setup` once in a Claude session **on the
  host** (not via `ccvm`) — it writes the keybinding to the editor's config, which then applies over SSH.
- **Native, no setup needed:** WezTerm, Ghostty, Kitty, Warp.

**Completion bell.** To make Claude *beep* when it finishes a turn or needs input, the VM sets
`preferredNotifChannel: "terminal_bell"` (a BEL byte that crosses SSH); turn the sound on, on the
host, in iTerm2 → Settings (`⌘,`) → Profiles → your profile → **Terminal** → uncheck **"Silence
bell"**. A VM-side sound hook can't help — the VM has no audio; only the bell crosses SSH.

## Network firewall (planned)

> **Status: not yet implemented — VM egress is open today.** The VM needs outbound internet to
> install packages, so for now it can reach the whole internet. Host isolation already protects your
> credentials and files; this section closes the remaining **exfiltration** path — a compromised dep
> sending what it can read (chiefly the mounted `~/Projects`) off-box.

**What a firewall can and can't do.** An egress firewall doesn't judge *intent* — it can't look at a
request and decide it's malicious. It judges **destination**: it flips the VM from "can reach all of
the internet" to "can reach only a handful of known hosts; everything else is dropped." That kills
the common case — automated supply-chain malware that phones home to an attacker-controlled server —
for almost no cost. It does **not** stop a determined attacker who abuses an *allowed* host (e.g.
pushing data to their own GitHub repo): **a trusted destination is not a trusted recipient.** Treat
it as a blast-radius reducer, not a guarantee.

**Why packet-filtering alone isn't enough.** nftables filters on IP/port, but the hosts we must
allow (Anthropic API, npm, PyPI, GitHub, …) sit behind shared, rotating CDN IP ranges — "allow
`github.com`" would in practice allow a whole CDN. Reliable allow-listing **by name** needs a
layer-7 chokepoint. So the planned design is layered:

- **nftables, default-deny** — drop all direct outbound from the VM;
- **a forced filtering proxy** (e.g. tinyproxy / Squid) as the only way out for HTTP/HTTPS — it
  allows a small list of **hostnames** (via SNI / `CONNECT`), not IPs: `api.anthropic.com`, the
  registries you use (npmjs, PyPI, Maven Central, crates.io …), `github.com` + your git remotes;
- **DNS forced** to a resolver restricted to those names — closes the DNS-tunnel exfil channel;
- **logging** of denied connections — a dependency suddenly dialing an unknown host is itself a
  tripwire.

It will ship as a step in [`scripts/vm-provision.sh`](scripts/vm-provision.sh) plus a small
`vm-firewall.sh` to view / edit / reload the hostname allowlist, with the rules + allowlist
version-controlled here so both Macs stay identical.

Defense in depth does the rest: the VM holds **no host secrets**, the OAuth token is injected per
session (never stored in the VM), and `~/Projects` — the only sensitive thing reachable — is already
in git and pushed, so residual exfil value ≈ source code that's already on GitHub.

<!-- TODO(firewall): once implemented, replace this stub with the actual nftables rules, the proxy
     config + hostname allowlist file, "how to allow a new host", and the DNS setup. Until then,
     VM egress is open. -->

## Start a new project the right way

```bash
# scaffold → open the editor → start the agent, in one line:
./05-new-project.sh my-app --redis && cd ../my-app && code . && claude
```

`code .` opens **VS Code on the project so you can watch and read the code while
Claude writes it** — they're the same files on disk, so edit in either. This is the
recommended setup: **editor (read) + Claude (write) side by side** on your main
screen (see [docs/workspace-and-monitoring.md](docs/workspace-and-monitoring.md)).
`--redis` is optional — it wires the Redis MCP for this project; omit it (or pass
`--no-mcp`) to skip. `make new-project NAME=my-app` also works.

It asks whether to add the **Redis MCP** to this project (or use `--redis` / `--no-mcp`).
Inside Claude, run `/brainstorm` to qualify the idea before any code. The
scaffold already includes a project `CLAUDE.md`, human `README.md`, the
`docs/` structure (PRD, specs, architecture, ADRs), `.gitignore`,
`.gitleaks.toml`, and CI workflows (tests, secret scan, dependency audit).

## Migrating an existing project from Augment (or another agent)

Coming from Augment Code/Intent (or any agent with cloud-side memory)? Its "memories", internal task
list, and accumulated understanding live in **its** cloud — Claude Code can't read them, and they
vanish when access ends. So migrate in **two phases** (full guide, incl. Phase 2:
[docs/migration-from-augment.md](docs/migration-from-augment.md)).

**Phase 1 — paste this into Augment** (select **Claude Opus** there), at the project root. It dumps
everything it knows — including a draft PRD / architecture / features (the seed of your brief & spec)
— into a `handover/` folder you then commit:

```text
You are handing this project off to another AI coding assistant, and your access to this workspace
is ending soon — your memories and internal task state will be permanently lost. Capture EVERYTHING
you know that a fresh assistant could NOT reconstruct from the code alone, into files in this repo,
so the handover is lossless. Be exhaustive and HONEST about status (never mark "done" what isn't).
No secrets. Put everything under a new handover/ folder.

Write:
1. handover/STATE.md — the perishable stuff first: your current task list / plan in progress
   (done / in-progress / next), what you were in the middle of and the immediate next step, and any
   open questions or blockers you were tracking.
2. handover/MEMORY.md — everything in YOUR memory that isn't obvious from the code: decisions and
   their rationale, constraints, agreed conventions, gotchas, dead-ends already ruled out, domain
   knowledge, owners/stakeholders, "why it is the way it is".
3. handover/DECISIONS.md — key technical decisions (datastore, frameworks, infra, notable libraries)
   in ADR style: context → decision → consequences.
4. A first-draft doc set the next assistant will verify & refine:
   - handover/PRD.md — problem, users, scope (in / out);
   - handover/ARCHITECTURE.md — components, data flow, data model, services, external dependencies;
   - handover/FEATURES.md — each significant feature: what it does, inputs/outputs, current status,
     and which tests cover it.
5. handover/GUIDELINES.md — your active guidelines/rules for this project, including anything from
   .augment-guidelines or your rules files.

When unsure, say so explicitly rather than guessing.
```

**Phase 2 — in `ccvm <project>`**: paste the Phase 2 prompt from the guide. Claude Code treats
`handover/` as a *source, not the truth* — it re-grounds every claim against the real code + git,
adapts to this kit's conventions, and writes the verified `CLAUDE.md` + `docs/` (PRD, specs,
architecture, ADRs). Delete `handover/` once absorbed.

## Per-project `.claude/settings.json` recipes (by stack)

A project's `.claude/settings.json` **merges with your global** `~/.claude/settings.json`
(allow-lists are unioned). Use the per-project file for **stack-specific** bits so tests run
**sandboxed without prompts**:
- **`env`** — point package caches at a **sandbox-writable** path (project-local) + test flags;
- **`sandbox.network.allowedDomains`** — the package registries the sandbox may reach;
- a few **`Bash(...)`** allows for tools not already in your global list.

Gitignore the cache dirs. Tune the sandbox live with **`/sandbox`** (see
[sandboxing docs](https://code.claude.com/docs/en/sandboxing)).

**Python (uv + pytest)**
```json
{
  "env": { "UV_CACHE_DIR": ".uv-cache", "TESTCONTAINERS_RYUK_DISABLED": "true" },
  "sandbox": { "network": { "allowedDomains": ["pypi.org", "files.pythonhosted.org"] } },
  "permissions": { "allow": ["Bash(uv:*)", "Bash(pytest:*)", "Bash(ruff:*)", "Bash(mypy:*)"], "deny": [], "ask": [] }
}
```
`.gitignore`: `.uv-cache/`

**Node / React (npm or pnpm + Vite)**
```json
{
  "env": { "npm_config_cache": ".npm-cache" },
  "sandbox": { "network": { "allowedDomains": ["registry.npmjs.org"] } },
  "permissions": { "allow": ["Bash(npm:*)", "Bash(pnpm:*)", "Bash(npx:*)", "Bash(vite:*)", "Bash(node:*)"], "deny": [], "ask": [] }
}
```
`.gitignore`: `.npm-cache/`  (pnpm store: `pnpm config set store-dir .pnpm-store` + gitignore it)

**Angular (ng)**
```json
{
  "env": { "npm_config_cache": ".npm-cache" },
  "sandbox": { "network": { "allowedDomains": ["registry.npmjs.org"] } },
  "permissions": { "allow": ["Bash(ng:*)", "Bash(npm:*)", "Bash(npx:*)", "Bash(node:*)"], "deny": [], "ask": [] }
}
```

**Java / Spring (Maven or Gradle)**
```json
{
  "env": { "GRADLE_USER_HOME": ".gradle" },
  "sandbox": { "network": { "allowedDomains": ["repo.maven.apache.org", "repo1.maven.org", "plugins.gradle.org", "services.gradle.org"] } },
  "permissions": { "allow": ["Bash(./mvnw:*)", "Bash(mvn:*)", "Bash(./gradlew:*)", "Bash(gradle:*)", "Bash(java:*)"], "deny": [], "ask": [] }
}
```
Maven: point the local repo at a writable path — `mvn -Dmaven.repo.local=.m2 …` — and gitignore `.m2/` `.gradle/`.

> **Integration tests** using Docker / testcontainers **can't run in the OS sandbox** (they
> need the Docker socket + container networking) → run those unsandboxed, or in a VM/devcontainer.

## What's in here

| Path | What it is |
|------|------------|
| `01-setup.sh` / `02-doctor.sh` | host installer (idempotent) / read-only health check |
| `03-vm-up.sh` | start + provision the always-on Colima VM — the isolated default env (`make vm-up`) |
| `04-vm-auth.sh` | authenticate the VM: `claude setup-token` → host-only token file (`make vm-auth`) |
| `05-new-project.sh` | scaffold a new project from `project-template/` (also `make new-project`) |
| `ccvm` | enter the VM at a project + open VS Code (the default isolated workflow) |
| `git-pr-merge` / `git-check` | host: push→PR→CI→squash-merge a committed branch / read-only GitHub state — JSON to `debug/git/` |
| `sync-project.sh` | pull updated kit infra files into an existing project (also `make sync-project`) |
| `grafana-up.sh` / `grafana-down.sh` | start / stop the Grafana dashboards — drives the OTEL/Grafana stack **inside the Colima VM** from the host + opens the browser |
| `scripts/` | the individual, re-runnable setup steps |
| `claude-config/CLAUDE.md` | **global engineering standards** (loaded every session) |
| `claude-config/settings.json` | model, permission allowlist, hook wiring (**host** profile: sandboxed) |
| `claude-config/settings.vm.json` | **VM** overlay: sandbox off + max autonomy (merged over the base by `03-vm-up.sh`; an org policy that requires the sandbox wins, see docs/isolation.md) |
| `claude-config/hooks/git-secret-guard.sh` | blocks `git commit`/`push` if gitleaks finds a secret |
| `claude-commands/` | `/brainstorm` `/spec` `/plan-feature` `/ship-check` `/doc-sync` |
| `project-template/` | the template `05-new-project.sh` copies from |
| `docs/claude-code-setup.md` | the full guide (also the "Claude Code setup" doc tab) |
| `docs/cheatsheet.md` | one-page daily reference |
| `docs/workspace-and-monitoring.md` | usage/limit tracking, context, OTEL dashboards, worktrees & multi-monitor layout |
| `docs/tooling-setup.md` | what the dev-tools step installs/wires + manual finishing steps |
| `docs/security-roadmap.md` | parked hardening plan: egress firewall + token capture-resistance |
| `docs/isolation.md` | the always-on Colima VM workflow (isolated default env) |
| `docs/migration-from-augment.md` | two-phase Augment→Claude Code handover: prompt 1 dumps Augment's state, prompt 2 (in the VM) verifies & adapts it |

## Keeping current

```bash
git -C path/to/claude-code-dev-setup pull   # get the latest kit (config symlinks update automatically)
./01-setup.sh                                  # idempotent re-run: MCP, global config; REPORTS skill updates
skills-update                                  # apply clean skill updates, ask for those with risk signals
./03-vm-up.sh                                  # re-provision: upgrades the VM tools that track "latest" (Node LTS, Go, kubectl, Helm, uv, Rust, .NET LTS, …)
# Claude Code self-updates in the background
```

Skill sources are third-party and unpinned, so their updates are **never applied unattended**:
`01-setup.sh` and the VM provisioning only report what is waiting. `skills-update` scans each update
of the skills you link for **risk signals** (new/changed script, new executable, binary, hook or
settings/MCP/plugin config, `allowed-tools`, `curl`/`wget`, pipe-to-shell, `eval`, `sudo`, `rm -rf`,
credential paths). A clean update (prose/docs only) is applied with a one-line summary; one with
signals is shown with the signals, the latest upstream commit and the diffstat, and waits for your
`y`. `--ask-all` asks for every update; `--check` lists only (with the signal count); `--yes` /
`SKILLS_AUTO_APPLY=1` applies unreviewed. `AUTO_YES=1` does not approve them. Signals are
heuristics, not a proof: a skill's prose is itself instructions.

**Existing projects** don't auto-update (the scaffold is a one-time copy). Global config
(`~/.claude`) is covered by the pull above. To pull updated kit *infra* files (secret-scan
hook, editorconfig, secret-scan CI) into a project — dry-run, then apply:
```bash
./sync-project.sh ../my-app            # show what differs (or: make sync-project DIR=../my-app)
./sync-project.sh ../my-app --apply    # copy them in, then review & commit
```
It never touches your customized files (CLAUDE.md, README, docs/, .gitignore, language CI).

## Uninstall / revert

Config files are symlinks into this repo; remove them and restore from the
backup the installer made:

```bash
rm ~/.claude/CLAUDE.md ~/.claude/settings.json ~/.claude/hooks/git-secret-guard.sh
rm ~/.claude/commands/{brainstorm,spec,plan-feature,ship,doc-sync}.md
rm -f /opt/homebrew/bin/{ccvm,git-pr-merge,git-check,skills-update}   # host CLIs linked by 03-vm-up / 01-setup
ls ~/.claude/backups/      # restore anything you want from here
```

## License

MIT — see [LICENSE](LICENSE).

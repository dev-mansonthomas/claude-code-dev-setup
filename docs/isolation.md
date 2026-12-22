# Isolated by default — the Colima VM

Everything runs inside an **always-on Colima Linux VM**: Claude Code, your tools, Docker
(testcontainers), and the Grafana monitoring stack. You **edit on the host** (VS Code,
Finder) — `~/Projects` is mounted into the VM — and **Claude + builds + tests run in the
VM**. The VM is the security boundary: a compromised dependency or agent action is confined
to the VM (it can touch the mounted `~/Projects`, but **not** `~/.ssh`, your keychain, or the
rest of macOS).

## One-time setup
```bash
./03-vm-up.sh            # or: make vm-up
```
It (idempotently):
- installs `colima` + `docker` (Homebrew) if missing;
- starts Colima with **`vz` + `virtiofs`**, **`~/Projects` mounted writable**, Docker on;
- sizes the VM by host RAM: **8 GB** (≤24 GB Mac) or **12 GB** (more) — `--cpu 4/6 --disk 60`;
- **provisions the VM** (`scripts/vm-provision.sh`): Claude Code, git/jq/gitleaks/uv, the kit's
  skills + global config, the full language/dev toolchain (Node, JDK+Maven, Go, Rust, .NET,
  redis-cli 8, luacheck, OpenTofu, fd, Playwright browsers, obscura), the MCP servers
  (context7/playwright/sequential-thinking/redis-docs/obscura) + the superpowers plugin,
  `claude-monitor`, and clones `claude-code-otel` — full list in [claude-code-setup.md](claude-code-setup.md) §5.6;
- links **`ccvm`** onto your PATH and installs a **LaunchAgent** so the VM **auto-starts at login**.

First time only, **authenticate the VM** — Claude in the VM has no browser, so use a long-lived
token generated on the host (needs a Claude Pro/Max/Team/Enterprise subscription):
```bash
./04-vm-auth.sh    # runs `claude setup-token`; you put the token in the host-side file it prepared (chmod 600)
```
`ccvm` injects it into every VM session — the token never lands in the VM image or under `~/Projects`,
so it can't be committed. Rotate by re-running `claude setup-token`; revoke at the Claude Console.
(Simpler, less safe: `export CLAUDE_CODE_OAUTH_TOKEN=…` in the VM's `~/.profile`, or just run
`claude` once inside the VM and finish the interactive login.)

## Daily workflow
```bash
ccvm <project>     # opens VS Code on the host + a Claude session INSIDE the VM
ccvm               # just shell into the VM (at ~/Projects)
```
`05-new-project.sh <name>` scaffolds under `~/Projects` then **auto-launches `ccvm`** (VS Code +
Claude in the VM). Edit in VS Code on your Mac; the VM sees the changes instantly.

## Host vs VM settings — opposite postures by design
The host and the VM **must not share** one `settings.json` — they want opposite security postures:

| | Sandbox | Permissions | Why |
|---|---|---|---|
| **Host** (symlinked `settings.json`) | **on** (Seatbelt) | `acceptEdits` + allow-list | the host is the sensitive environment — lock it down |
| **VM** (`settings.json` real file) | **off** | **`auto`** (via `ccvm`) + broad allow-list | the VM **is** the boundary — a classifier gates destructive ops, everything else auto-runs |

The VM posture lives in [`claude-config/settings.vm.json`](../claude-config/settings.vm.json) (the deltas:
`sandbox.enabled=false`, `permissions.defaultMode=acceptEdits`, a broad `allow` list, and an
`autoMode.environment` that trusts the VM's own IaC edits). `03-vm-up.sh` merges it over the base and
writes a **real** `~/.claude/settings.json` in the VM, **regenerated every run** so it stays in sync with
the kit; the host keeps the symlinked, sandboxed profile. **`ccvm` launches Claude with
`--permission-mode auto`** (the CLI flag overrides `defaultMode`, so `acceptEdits` is only the fallback for
a bare `claude`): a safety classifier gates destructive/outward ops (`rm -rf`, `terraform destroy`, force
push…) while everything else runs hands-off.

> **Why not `bypassPermissions` / `--dangerously-skip-permissions`?** It's **disabled by org policy** on
> managed (Redis Enterprise) accounts — a no-op there — and was buggy besides. **`--permission-mode auto`**
> is the reliable autonomous mechanism (`ccvm` exposes `CCVM_SAFE=1` for acceptEdits-only, and `CCVM_YOLO=1`
> to request bypass where policy allows).

> **Org policy can force the inner sandbox back on.** Managed settings outrank `settings.vm.json`. The Redis
> policy sets `sandbox.enabled` and `sandbox.failIfUnavailable`, so without bubblewrap Claude refuses to start
> in the VM (*"sandbox required but unavailable"*). `vm-provision.sh` therefore installs **bubblewrap + socat**,
> plus an AppArmor profile scoped to `/usr/bin/bwrap`. Ubuntu 24.04 blocks unprivileged user namespaces by
> default (`kernel.apparmor_restrict_unprivileged_userns=1`), and the profile grants `userns` to bwrap only
> instead of lifting that restriction system-wide. Under that policy, Bash commands run sandboxed, with the
> org's network allowlist and write limits. A command the sandbox blocks is retried unsandboxed through the
> normal permission flow (auto mode's classifier, plus the org's own guard hook). Expect some extra friction
> on installs, caches outside the project, and hosts missing from the allowlist.

## Monitoring (Grafana) lives in the VM
No second VM — the OTEL/Grafana stack runs in the same Colima VM:
```bash
ccvm                                   # into the VM
cd ~/claude-code-otel && make up     # start collector + Prometheus + Grafana
```
Open **http://localhost:3000** on your Mac (admin/admin) — Lima forwards the VM's local
ports to the host. Claude's telemetry (`settings.json` → `localhost:4317`) reaches the
collector in the VM automatically.

## Performance & caveats
- **Mounts are slower than native disk for many small files.** Keep caches/deps on the VM's
  native disk via the per-project `env` (`.uv-cache`, `npm_config_cache`, `GRADLE_USER_HOME`…
  — see the README recipes), not on the mounted source.
- **The writable mount is a scoped hole:** the VM can write `~/Projects`. Keep secrets out of
  the VM and rely on host separation for everything else.
- **Outbound network is currently unrestricted** — the VM can reach the whole internet, so a
  compromised dep could exfiltrate what it reads. An egress allowlist is planned; see the
  README's *Network firewall* section. Until then, treat VM egress as open.
- **Resources:** the VM holds 8–12 GB while running. Stop it with `colima stop` if needed.
- **Two environments:** the VM has its own `~/.claude`. The kit's config is symlinked from the
  **mounted** repo, so editing the kit on the host updates the VM too.
- **Skill updates are gated.** Skill sources are third-party and unpinned, and a skill is instructions
  Claude follows. `./03-vm-up.sh` therefore only *detects* upstream updates and reports them; nothing is
  applied until you run **`skills-update`** in the VM. It applies updates that raise no risk signal
  (prose/docs only) and shows + asks for those that do (scripts, executables, binaries, hooks/config,
  `allowed-tools`, downloads, pipe-to-shell, credential paths); `--ask-all` asks for every update. `AUTO_YES=1` does **not** approve updates; the explicit
  opt-out is `SKILLS_AUTO_APPLY=1 ./03-vm-up.sh` (applies unreviewed).
- **Options are environment variables.** `./03-vm-up.sh --help` lists every one with its consequences,
  and the same list is recapped at the end of each run. Only documented variables are forwarded into
  the VM — never the rest of your environment, never secrets.

## Trim the host to VM-only (optional)
Once everything runs in the VM, the **host** copies of the monitoring stack are redundant — and
because the `docker` CLI now talks to the Colima daemon, starting them from the host competes with
the VM's stack for ports 3000/4317. **Keep `claude` on the host** (you need it for `claude
setup-token`); drop the rest:
```bash
./grafana-down.sh 2>/dev/null || true     # stop any host-launched dashboards
rm -rf ~/Tools/claude-code-otel           # host OTEL clone — the VM has its own at ~/claude-code-otel
uv tool uninstall claude-monitor 2>/dev/null || true   # optional — monitoring lives in the VM now
brew uninstall claude-squad 2>/dev/null || true        # optional — removes the 'cs' alias too
```
A later `./01-setup.sh` re-run would reinstall these; pass `--no-extras` to keep the host lean. The
host's `~/.claude` config (skills, MCP, settings) is harmless to keep — it's just unused while you
work in the VM.

## Isolation spectrum
| Level | Isolation | Notes |
|---|---|---|
| OS sandbox (Seatbelt) | per-command | lightweight; blocks net/Docker → friction for installs/integration |
| Devcontainer | namespaces + firewall | shares the host kernel; good middle ground |
| **Colima VM (this)** | **full kernel** | strongest; Docker native; always-on; the default here |

## Undo
```bash
colima stop                                   # stop the VM
launchctl unload ~/Library/LaunchAgents/com.$USER.colima.plist   # stop auto-start
rm ~/Library/LaunchAgents/com.$USER.colima.plist
colima delete                                 # remove the VM entirely
```

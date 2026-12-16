# Spec: risk-based review in `skills-update`

## Problem
`skills-update` asked `[y/N]` for every source with an update and listed only file names and a diffstat. The user had nothing to base a "no" on, so every prompt was a rubber stamp. Applying everything blindly (`--yes`) would drop the review entirely, and a skill is instructions Claude follows, sometimes with bundled scripts.

## Behaviour
For every source with an upstream update, `20-skills.sh` computes **risk signals**. It looks only at the files of the skills that source actually links: the filter allowlist, or every file when the source has no filter. Each signal is one line, `CODE: path — detail`:

| Code | Raised when |
|---|---|
| `NEW_SCRIPT` | an added file is a script (`.sh .bash .zsh .py .js .mjs .cjs .ts .rb .pl .ps1 .php`) |
| `SCRIPT_CHANGED` | an existing script is modified |
| `EXECUTABLE` | a file is created executable, or gains the exec bit |
| `BINARY` | a binary file is added or changed |
| `CONFIG` | hooks, `settings.json`, `.mcp.json`, `plugin.json` or `.claude-plugin/` change (they can run code) |
| `ALLOWED_TOOLS` | an added line in a `SKILL.md` touches `allowed-tools` |
| `NETWORK` | an added line calls `curl`/`wget`/`Invoke-WebRequest` |
| `EXEC` | an added line pipes into a shell, or uses `eval`, `base64 -d`, `chmod +x`, `sudo` or `rm -rf` |
| `SECRETS` | an added line names a credential (`~/.ssh/id_*`, `~/.aws/credentials`, `*_API_KEY`, `*_TOKEN`) |

Signals are de-duplicated per code and file. The list is capped at 20 lines, and the remaining count is printed.

### Modes
- `--review` (what `skills-update` runs, in a terminal):
  - **no signal**: the update is shown in short form (latest upstream commit and the changed skills) and **applied without asking**;
  - **one or more signals**: the full preview, including the signals and the diffstat, is shown and `[y/N]` is asked, as before.
- `--ask-all`: implies `--review` and always asks, which is the old behaviour.
- `--check` (provisioning; never applies anything): the "update waiting" line now ends with `; N risk signal(s)`.
- `--yes` / `SKILLS_AUTO_APPLY=1`: unchanged. Everything is applied and no signal is computed.
- Without a terminal, `--review` still falls back to `--check`.

The preview always shows the latest upstream commit, as `<sha> <date> <subject>`.

## Out of scope
- Signals are heuristics, not a security proof. A clean update can still change what Claude is told to do, since prose in a `SKILL.md` is instructions. This is the accepted trade-off. `--ask-all` restores a prompt for every update.
- The pattern list is not configurable.

## Acceptance
- A prose-only `SKILL.md` change in review mode is applied without calling the confirmation prompt.
- An added script, an added `curl … | sh` line, a new executable, or a changed `allowed-tools` each raises its signal, and review mode asks.
- A risky change in a skill that the source's filter excludes raises no signal.
- `--ask-all` asks even for a clean update.
- `--check` reports the signal count and applies nothing.
- The existing behaviour of `--yes`, `--check` and the no-terminal fallback is unchanged.

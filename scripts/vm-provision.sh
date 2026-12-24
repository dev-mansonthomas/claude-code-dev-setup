#!/usr/bin/env bash
# vm-provision.sh — provision the Colima Linux VM as a full Claude Code dev box.
# Runs INSIDE the VM (Ubuntu). Idempotent. Invoked by 03-vm-up.sh as:
#     vm-provision.sh <KIT_DIR>
# Installs Claude Code + git/jq/gitleaks/uv, reuses the (mounted) kit for skills + global
# config, installs claude-monitor, and clones claude-code-otel for in-VM Grafana monitoring.
set -uo pipefail
KIT="${1:-}"

# Shared version pins (single source of truth — see scripts/versions.env).
if [ -f "${KIT}/scripts/versions.env" ]; then
  # shellcheck source=/dev/null
  . "${KIT}/scripts/versions.env"
fi
: "${PW_MCP_VERSION:=0.0.88}"  # fallback if versions.env is missing

say(){  printf '\033[34m•\033[0m %s\n' "$*"; }
ok(){   printf '\033[32m✓\033[0m %s\n' "$*"; }
warn(){ printf '\033[33m!\033[0m %s\n' "$*" >&2; }
has(){  command -v "$1" >/dev/null 2>&1; }

say "Provisioning the VM as a Claude Code dev box…"

# --- base tools ------------------------------------------------------------
# zsh: match the host's interactive shell (Claude's command tool still runs bash, so keep scripts
# POSIX/bash-portable).
if has apt-get; then
  sudo apt-get update -qq >/dev/null 2>&1 || true
  # python3-venv gives stdlib `python3 -m venv` its `ensurepip` (Ubuntu splits it out); python3-pip
  # for a system pip. `uv` (installed later) is still the recommended env tool, but many projects
  # (esp. ones migrated from other agents) assume plain `python -m venv`.
  sudo apt-get install -y -qq git jq curl ca-certificates build-essential zsh shellcheck python3-venv python3-pip unzip >/dev/null 2>&1 || warn "apt install issues"
fi
# --- git >= 2.45 -------------------------------------------------------------------------------
# Ubuntu 24.04 ships git 2.43; /claude-api prompt-audit reads history with git >= 2.45 options. The
# Ubuntu Git Maintainers' PPA (ppa:git-core/ppa) tracks the current stable git. It is declared by hand
# (the image has no add-apt-repository), and its signing key, fetched from the Ubuntu keyserver, must
# match the pinned fingerprint before apt trusts it. Later runs upgrade git through the apt line above.
GIT_MIN="2.45"
GIT_PPA_FPR="F911AB184317630C59970973E363C90F8F1B6217"   # Launchpad PPA for Ubuntu Git Maintainers
gitv="$(git --version 2>/dev/null | awk '{print $3}')"
if has apt-get && [ "$(printf '%s\n' "$GIT_MIN" "${gitv:-0}" | sort -V | head -1)" != "$GIT_MIN" ]; then
  say "upgrading git ${gitv:-?} -> current stable (ppa:git-core/ppa)…"
  gcode="$(awk -F= '/^VERSION_CODENAME=/{print $2}' /etc/os-release 2>/dev/null)"
  gkt="$(mktemp -d)"
  if curl -fsSL "https://keyserver.ubuntu.com/pks/lookup?op=get&options=mr&search=0x${GIT_PPA_FPR}" -o "$gkt/key.asc" 2>/dev/null \
     && [ "$(gpg --show-keys --with-colons "$gkt/key.asc" 2>/dev/null | awk -F: '/^fpr:/{print $10; exit}')" = "$GIT_PPA_FPR" ] \
     && gpg --dearmor < "$gkt/key.asc" 2>/dev/null | sudo tee /usr/share/keyrings/git-core-ppa.gpg >/dev/null; then
    printf 'Types: deb\nURIs: https://ppa.launchpadcontent.net/git-core/ppa/ubuntu\nSuites: %s\nComponents: main\nSigned-By: /usr/share/keyrings/git-core-ppa.gpg\n' "${gcode:-noble}" \
      | sudo tee /etc/apt/sources.list.d/git-core-ppa.sources >/dev/null
    sudo apt-get update -qq >/dev/null 2>&1 || true
    sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq git >/dev/null 2>&1 || true
    gitv="$(git --version 2>/dev/null | awk '{print $3}')"
    if [ "$(printf '%s\n' "$GIT_MIN" "${gitv:-0}" | sort -V | head -1)" = "$GIT_MIN" ]; then ok "git $gitv"
    else warn "git is still ${gitv:-missing} after adding ppa:git-core/ppa (prompt-audit will skip git history)."; fi
  else
    warn "could not fetch or verify the git-core PPA key (offline, or fingerprint mismatch) — keeping git ${gitv:-?}."
  fi
  rm -rf "$gkt"
fi
# Make zsh the interactive login shell for this user (matches the host).
if has zsh && [ "$(getent passwd "$(id -un)" | cut -d: -f7)" != "$(command -v zsh)" ]; then
  if sudo chsh -s "$(command -v zsh)" "$(id -un)" 2>/dev/null; then ok "zsh is the VM login shell"; else warn "could not chsh to zsh (cosmetic)."; fi
fi

# --- Claude Code's Bash sandbox: bubblewrap + socat ------------------------------------------
# The kit's own VM profile turns the inner sandbox OFF (the VM is the boundary), but an organization's
# managed settings win: the Redis policy sets sandbox.enabled + sandbox.failIfUnavailable, so without
# bubblewrap Claude refuses to start ("sandbox required but unavailable"). Install it so Claude starts;
# commands then run sandboxed under that policy (its network allowlist, write limits), and a command the
# sandbox blocks is retried unsandboxed through the normal permission flow (auto mode's classifier).
# Ubuntu 24.04 restricts unprivileged user namespaces through AppArmor
# (kernel.apparmor_restrict_unprivileged_userns=1), which breaks bwrap; a profile scoped to /usr/bin/bwrap
# grants it `userns` (Ubuntu's own pattern for such apps) instead of lifting the restriction system-wide.
if has apt-get; then
  sudo apt-get install -y -qq bubblewrap socat >/dev/null 2>&1 || warn "could not install bubblewrap/socat"
fi
if has bwrap && [ "$(sysctl -n kernel.apparmor_restrict_unprivileged_userns 2>/dev/null)" = 1 ] && has apparmor_parser; then
  bwprof=/etc/apparmor.d/bwrap
  bwwant='abi <abi/4.0>,
include <tunables/global>

# Installed by claude-code-dev-setup (vm-provision.sh): lets bubblewrap create user namespaces.
profile bwrap /usr/bin/bwrap flags=(unconfined) {
  userns,
  include if exists <local/bwrap>
}'
  if [ "$(cat "$bwprof" 2>/dev/null)" != "$bwwant" ]; then
    if ! { printf '%s\n' "$bwwant" | sudo tee "$bwprof" >/dev/null && sudo apparmor_parser -r "$bwprof"; }; then
      warn "could not load the AppArmor profile for bwrap"
    fi
  fi
fi
if has bwrap && bwrap --ro-bind / / --dev /dev --proc /proc --unshare-all true 2>/dev/null; then
  ok "bubblewrap works (Claude Code's Bash sandbox can start)"
else
  warn "bubblewrap is missing or cannot create a sandbox — Claude Code will refuse to start if the org policy requires the sandbox"
fi

# --- git identity: inherit the host's by default (so VM commits aren't anonymous) ----------
# 03-vm-up.sh passes GIT_USER_NAME/GIT_USER_EMAIL from the host's global git config. We set them in
# the VM only if unset, so a deliberate VM-side identity is never clobbered.
if has git; then
  if [ -n "${GIT_USER_NAME:-}" ] && [ -z "$(git config --global user.name 2>/dev/null)" ]; then
    git config --global user.name "$GIT_USER_NAME"
  fi
  if [ -n "${GIT_USER_EMAIL:-}" ] && [ -z "$(git config --global user.email 2>/dev/null)" ]; then
    git config --global user.email "$GIT_USER_EMAIL"
  fi
  un="$(git config --global user.name 2>/dev/null)"
  if [ -n "$un" ]; then
    ok "git identity: $un <$(git config --global user.email 2>/dev/null)>"
  else
    warn "git identity still unset (host had none) — set it in the VM: git config --global user.name/email"
  fi
fi

# --- network / debug tooling (all CLI, text output the agent can read) -----
# DNS (dig/host/nslookup), port reachability (telnet, nc), path+latency (ping/traceroute/mtr),
# packet capture (tcpdump, and tshark = Wireshark's CLI — the closest thing the agent can use;
# capture needs sudo/CAP_NET_RAW, which `lima` has), listening sockets (ss/netstat/lsof), a direct
# TLS/cert inspection (openssl). (redis-cli comes from the official Redis repo below — 8.x.) socat is
# installed with bubblewrap above (Claude Code's sandbox needs both).
# DEBIAN_FRONTEND=noninteractive silences tshark's "allow non-root capture?" debconf prompt
# (default no; use `sudo tshark`/`sudo tcpdump`).
if has apt-get; then
  say "installing network/debug tools (dig, telnet, nc, tcpdump, tshark, …)…"
  sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
    dnsutils telnet netcat-openbsd iputils-ping traceroute mtr-tiny \
    tcpdump tshark iproute2 net-tools lsof openssl \
    >/dev/null 2>&1 || warn "some network/debug tools failed to install"
fi

# --- redis-cli 8.x (official Redis apt repo; Ubuntu ships only 7.0.x) ----------------------
# Projects target Redis 8.x (Search/JSON/Functions) — keep the CLI current. CLI only; the SERVER
# always runs in Docker per project. Skips if 8.x is already present.
if has apt-get && grep -q ' 8\.' <<<"$(redis-cli --version 2>/dev/null)"; then
  sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --only-upgrade redis-tools >/dev/null 2>&1 || true
fi
if has apt-get && ! grep -q ' 8\.' <<<"$(redis-cli --version 2>/dev/null)"; then
  say "installing redis-cli 8.x (official Redis apt repo)…"
  codename="$(awk -F= '/^VERSION_CODENAME=/{print $2}' /etc/os-release 2>/dev/null)"
  curl -fsSL https://packages.redis.io/gpg 2>/dev/null | sudo gpg --dearmor -o /usr/share/keyrings/redis-archive-keyring.gpg 2>/dev/null
  echo "deb [signed-by=/usr/share/keyrings/redis-archive-keyring.gpg] https://packages.redis.io/deb ${codename:-noble} main" \
    | sudo tee /etc/apt/sources.list.d/redis.list >/dev/null
  sudo apt-get update -qq >/dev/null 2>&1 || true
  if sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq redis-tools >/dev/null 2>&1; then
    ok "redis-cli $(redis-cli --version 2>/dev/null | awk '{print $2}')"
  else
    warn "redis-cli 8.x install failed (kept whatever was there)."
  fi
fi

# --- extra debug tooling (general-purpose, CLI) ----------------------------
# strace (syscalls of a stuck/failing process), htop + the procps suite (ps/top/free/vmstat),
# nmap (port scan, broader than telnet/nc), httpie (readable HTTP client), yq (jq-for-YAML).
if has apt-get; then
  say "installing debug tools (strace, htop, nmap, httpie, yq)…"
  sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
    strace htop procps nmap httpie yq \
    >/dev/null 2>&1 || warn "some debug tools failed to install"
fi

# grpcurl: probe gRPC endpoints. Not in apt — fetch the static binary from GitHub (like gitleaks).
gver="1.9.4"
if ! has grpcurl || [ "$(grpcurl --version 2>&1 | awk '{print $2}')" != "v${gver}" ]; then
  say "installing grpcurl…"
  case "$(uname -m)" in aarch64|arm64) garch="arm64";; *) garch="x86_64";; esac
  gt="$(mktemp -d)"
  if curl -fsSL "https://github.com/fullstorydev/grpcurl/releases/download/v${gver}/grpcurl_${gver}_linux_${garch}.tar.gz" -o "$gt/g.tgz" 2>/dev/null \
     && tar -xzf "$gt/g.tgz" -C "$gt" grpcurl 2>/dev/null \
     && sudo install "$gt/grpcurl" /usr/local/bin/grpcurl 2>/dev/null; then
    ok "grpcurl $gver"
  else
    warn "grpcurl install failed (optional)."
  fi
  rm -rf "$gt"
fi

# --- fd (fast, user-friendly file finder; used by search skills like file-search) -----------
# Ubuntu ships it as the 'fd-find' package with the binary named 'fdfind' (name clash with
# another package), so symlink 'fd' — that's the name tools and skills actually call.
if ! has fd && has apt-get; then
  say "installing fd (fd-find)…"
  if sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq fd-find >/dev/null 2>&1; then
    fdbin="$(command -v fdfind || true)"
    if [ -n "$fdbin" ]; then sudo ln -sfn "$fdbin" /usr/local/bin/fd; fi
    ok "fd (fd-find → /usr/local/bin/fd)"
  else
    warn "fd-find install failed."
  fi
fi

# --- delta (git-delta: syntax-highlighted diffs + side-by-side conflict review; nice for worktree
# streams that rebase on main). Prebuilt GitHub binary (apt lags). Wire it into git as the pager
# ONLY when no pager is set, so a deliberate user choice isn't clobbered.
dver="0.25.0"
if ! has delta || [ "$(delta --version 2>/dev/null | awk '{print $2}')" != "$dver" ]; then
  case "$(uname -m)" in aarch64|arm64) darch="aarch64";; *) darch="x86_64";; esac
  say "installing delta ${dver} (${darch}-linux)…"
  dlt="$(mktemp -d)"; dsub="delta-${dver}-${darch}-unknown-linux-gnu"
  if curl -fsSL "https://github.com/dandavison/delta/releases/download/${dver}/${dsub}.tar.gz" -o "$dlt/d.tgz" 2>/dev/null \
     && tar -xzf "$dlt/d.tgz" -C "$dlt" "${dsub}/delta" 2>/dev/null \
     && sudo install "$dlt/${dsub}/delta" /usr/local/bin/delta 2>/dev/null; then
    ok "delta ${dver}"
    if has git && [ -z "$(git config --global core.pager 2>/dev/null)" ]; then
      git config --global core.pager delta
      git config --global interactive.diffFilter 'delta --color-only'
      git config --global delta.navigate true
      git config --global merge.conflictstyle zdiff3
      ok "git configured to use delta (pager + zdiff3 conflicts)"
    fi
  else
    warn "delta install failed (optional; plain git diffs still work)."
  fi
  rm -rf "$dlt"
fi

# --- ast-grep (structural code search/rewrite on the AST; pairs with rg/fd for the file-search skill)
# Prebuilt binary from GitHub releases (a .zip — unzip via python3 to avoid an extra dep). Install ONLY
# the `ast-grep` binary: the archive also ships an `sg` alias that would collide with util-linux `sg`.
agver="0.51.4"
if ! has ast-grep || [ "$(ast-grep --version 2>/dev/null | awk '{print $2}')" != "$agver" ]; then
  case "$(uname -m)" in aarch64|arm64) agarch="aarch64";; *) agarch="x86_64";; esac
  say "installing ast-grep ${agver} (${agarch}-linux)…"
  agt="$(mktemp -d)"
  if curl -fsSL "https://github.com/ast-grep/ast-grep/releases/download/${agver}/app-${agarch}-unknown-linux-gnu.zip" -o "$agt/ag.zip" 2>/dev/null \
     && python3 -m zipfile -e "$agt/ag.zip" "$agt/" 2>/dev/null \
     && [ -f "$agt/ast-grep" ] \
     && sudo install "$agt/ast-grep" /usr/local/bin/ast-grep 2>/dev/null; then
    ok "ast-grep ${agver}"
  else
    warn "ast-grep install failed (optional; the file-search skill's structural search won't work)."
  fi
  rm -rf "$agt"
fi

# --- uv --------------------------------------------------------------------
if ! has uv; then
  say "installing uv…"
  curl -LsSf https://astral.sh/uv/install.sh | sh >/dev/null 2>&1 || warn "uv install issue"
else
  uv self update >/dev/null 2>&1 || true   # keep the standalone uv current (no-op when it is)
fi
export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$PATH"
# ruff — the Python linter/formatter that the global CLAUDE.md defaults to (and settings.json already
# allow-lists as `Bash(ruff:*)`). Install it as a uv tool so `ruff` is on PATH for any project.
# mypy/pytest stay per-project (they need the project's deps), added there via `uv add --dev`.
if has uv && ! has ruff; then
  say "installing ruff (Python linter/formatter, uv tool)…"
  uv tool install ruff >/dev/null 2>&1 || warn "ruff install failed (fallback: uvx ruff)."
elif has uv; then
  uv tool upgrade --all >/dev/null 2>&1 || true   # ruff, yamllint, yamale, claude-monitor, …
fi

# --- gitleaks (Linux binary; powers the secret-scan hooks) -----------------
if ! has gitleaks; then
  say "installing gitleaks…"
  ver="8.30.1"; arch="$(uname -m)"; case "$arch" in aarch64|arm64) gla="arm64";; *) gla="x64";; esac
  t="$(mktemp -d)"
  if curl -fsSL "https://github.com/gitleaks/gitleaks/releases/download/v${ver}/gitleaks_${ver}_linux_${gla}.tar.gz" -o "$t/g.tgz" 2>/dev/null \
     && tar -xzf "$t/g.tgz" -C "$t" gitleaks 2>/dev/null \
     && sudo install "$t/gitleaks" /usr/local/bin/gitleaks 2>/dev/null; then
    ok "gitleaks $ver"
  else
    warn "gitleaks install failed (the secret hook will fail-open)."
  fi
  rm -rf "$t"
fi

# --- Claude Code (native installer works on Linux) ------------------------
if ! has claude && [[ ! -x "$HOME/.local/bin/claude" ]]; then
  say "installing Claude Code…"
  curl -fsSL https://claude.ai/install.sh | bash >/dev/null 2>&1 || warn "Claude Code install issue"
fi
export PATH="$HOME/.local/bin:$PATH"

# --- Node.js (npx runtime for Context7/Playwright/sequential-thinking MCP + Node projects) --
# Tracks the CURRENT LTS: NodeSource repos are per major, so a new LTS major (e.g. 24 -> 26) re-runs
# setup_lts.x to switch the repo; within a major, apt upgrades to its latest release.
node_lts="$(curl -fsSL https://nodejs.org/dist/index.json 2>/dev/null | jq -r '[.[]|select(.lts!=false)][0].version // empty' 2>/dev/null)"
node_cur="$(node -v 2>/dev/null || true)"
if ! has node || { [ -n "$node_lts" ] && [ "${node_cur%%.*}" != "${node_lts%%.*}" ]; }; then
  say "installing Node.js LTS${node_lts:+ ($node_lts)}${node_cur:+, replacing $node_cur}…"
  if curl -fsSL https://deb.nodesource.com/setup_lts.x | sudo -E bash - >/dev/null 2>&1 \
     && sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nodejs >/dev/null 2>&1; then
    ok "node $(node -v 2>/dev/null)"
  else
    warn "Node install failed — npx-based MCP servers and Node projects won't work."
  fi
elif [ -n "$node_lts" ] && [ "$node_cur" != "$node_lts" ]; then
  say "upgrading Node.js $node_cur -> latest of ${node_lts%%.*}…"
  if sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --only-upgrade nodejs >/dev/null 2>&1; then
    ok "node $(node -v 2>/dev/null)"
  else
    warn "Node upgrade failed (keeping $node_cur)."
  fi
fi

# --- browser testing: Playwright browsers + system libs (web / SPA testing & screenshots) -----
# Chromium/Firefox/WebKit need system libraries to launch (libnss3, libgbm1, libasound2t64,
# gstreamer for webkit, fonts…) that only apt/root can install. `playwright install --with-deps`
# installs the browser binaries (into ~/.cache/ms-playwright, reused by the Playwright MCP and any
# project's @playwright/test) AND those libs via sudo apt — self-maintaining across Ubuntu/Chromium
# versions (vs a hardcoded lib list). corepack enables pnpm/yarn for React+Vite / Angular. CHROME_BIN
# points Angular's `ng test` (Karma ChromeHeadless) at Playwright's Chromium — on arm64 there's no
# system google-chrome (amd64-only) and Ubuntu's chromium is a snap, so we reuse Playwright's build.
# Fonts (emoji + CJK) stop screenshots rendering international text as boxes.
if has npx; then
  # ONE pinned Playwright serves BOTH the Playwright MCP and the ad-hoc `playwright` CLI, so the
  # cached browser revisions can never drift from what either path requests ("Executable doesn't
  # exist"). @playwright/mcp is the single source of truth (it pins an ALPHA Playwright build); we
  # read that exact version, install it GLOBALLY, and download its browsers. Bump via versions.env.
  pw_ver="$(npm view "@playwright/mcp@${PW_MCP_VERSION}" dependencies.playwright 2>/dev/null | tr -d '^~ ')"
  if [ -n "$pw_ver" ]; then
    say "installing Playwright ${pw_ver} (matches @playwright/mcp@${PW_MCP_VERSION}) + browsers + system libs…"
    sudo npm install -g "playwright@${pw_ver}" >/dev/null 2>&1 \
      || warn "global playwright@${pw_ver} install failed (the ad-hoc CLI path may miss it)."
    playwright install --with-deps chromium firefox webkit >/dev/null 2>&1 \
      || warn "Playwright browser/deps install failed (browser tests may not launch)."
  else
    warn "could not resolve @playwright/mcp@${PW_MCP_VERSION}'s Playwright version — falling back to playwright@latest (may drift from the MCP)."
    npx --yes playwright@latest install --with-deps chromium firefox webkit >/dev/null 2>&1 \
      || warn "Playwright browser/deps install failed (browser tests may not launch)."
  fi
  sudo corepack enable >/dev/null 2>&1 || true
  sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq fonts-noto-color-emoji fonts-noto-cjk >/dev/null 2>&1 || true
  # Expose Playwright's Chromium as a stable system Chrome (CHROME_BIN) for Angular Karma / ng test.
  chrome_bin="$(find "$HOME/.cache/ms-playwright" -maxdepth 3 -path '*chromium-*/chrome-linux/chrome' -type f 2>/dev/null | sort -V | tail -1)"
  if [ -n "$chrome_bin" ]; then
    sudo ln -sfn "$chrome_bin" /usr/local/bin/chrome
    echo 'export CHROME_BIN=/usr/local/bin/chrome' | sudo tee /etc/profile.d/chrome-bin.sh >/dev/null
    ok "CHROME_BIN -> Playwright Chromium (Angular Karma / ng test)"
  fi
fi

# --- JVM toolchain: OpenJDK 25 (LTS) + Maven 3.9 (Spring / Jedis / Java projects) -----------
# Ubuntu 24.04 ships OpenJDK 25 (noble-updates; = Java 25, parity with projects' eclipse-temurin:25
# images) but only Maven 3.8.7, so Maven 3.9.x comes from the Apache binary. JAVA_HOME is exported
# (login shells) for Maven/Gradle. A VM on another major (e.g. 21) is switched to 25: the old JDK
# stays installed (set JAVA_HOME to it for a project that needs it), but java/javac point at 25.
JDK_MAJOR=25
jmaj="$(java -version 2>&1 | awk -F'"' '/version/{split($2,v,"."); print v[1]; exit}')"
if has apt-get; then
  if [ "$jmaj" != "$JDK_MAJOR" ]; then
    say "installing OpenJDK ${JDK_MAJOR}${jmaj:+ (default was Java $jmaj)}…"
    if sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "openjdk-${JDK_MAJOR}-jdk" >/dev/null 2>&1; then
      jdir=""; for d in /usr/lib/jvm/java-"${JDK_MAJOR}"-openjdk-*; do [ -d "$d" ] && jdir="$d" && break; done
      if [ -n "$jdir" ]; then
        for t in java javac jar javadoc jshell keytool; do
          [ -x "$jdir/bin/$t" ] && sudo update-alternatives --set "$t" "$jdir/bin/$t" >/dev/null 2>&1 || true
        done
      fi
      jmaj="$(java -version 2>&1 | awk -F'"' '/version/{split($2,v,"."); print v[1]; exit}')"
      if [ "$jmaj" = "$JDK_MAJOR" ]; then ok "java $jmaj (OpenJDK, default)"; else warn "OpenJDK ${JDK_MAJOR} installed but java is still ${jmaj:-missing}"; fi
    else
      warn "openjdk-${JDK_MAJOR}-jdk install failed"
    fi
  else
    sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --only-upgrade "openjdk-${JDK_MAJOR}-jdk" >/dev/null 2>&1 || true
  fi
fi
if has java; then
  jh="$(dirname "$(dirname "$(readlink -f "$(command -v java)")")")"
  echo "export JAVA_HOME=$jh" | sudo tee /etc/profile.d/jdk.sh >/dev/null
fi
if has java && ! has mvn; then
  say "installing Maven 3.9 (Apache binary; apt only has 3.8.x)…"
  mver="3.9.16"; mt="$(mktemp -d)"
  # archive.apache.org keeps every release (dlcdn drops old ones -> 404 once a 3.9.x rotates).
  if curl -fsSL "https://archive.apache.org/dist/maven/maven-3/${mver}/binaries/apache-maven-${mver}-bin.tar.gz" -o "$mt/m.tgz" 2>/dev/null \
     && sudo tar -xzf "$mt/m.tgz" -C /opt 2>/dev/null \
     && sudo ln -sfn "/opt/apache-maven-${mver}/bin/mvn" /usr/local/bin/mvn; then
    ok "maven $mver"
  else
    warn "Maven 3.9 install failed (fallback: sudo apt-get install -y maven → 3.8.x)."
  fi
  rm -rf "$mt"
fi

# --- Lua tooling: luacheck (lint Redis Functions / Lua scripts) -----------------------------
# lua-language-server / stylua aren't in apt; luacheck (the standard Lua linter) installs via luarocks.
if has apt-get && ! has luacheck; then
  say "installing Lua + luacheck (linter for Redis Lua / Functions)…"
  sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq lua5.4 luarocks >/dev/null 2>&1 || warn "lua/luarocks install failed"
  sudo luarocks install luacheck >/dev/null 2>&1 || warn "luacheck install failed"
fi

# --- OpenTofu (Terraform-compatible IaC) — VALIDATE-ONLY in the VM --------------------------
# The VM runs the credential-free build-time checks — `tofu fmt -check`, `tofu init -backend=false`,
# `tofu validate`. `tofu plan/apply` need cloud creds + backend state, so they stay on the HOST
# (deploy side). Static binary from GitHub releases, like grpcurl/gitleaks.
tofuver="1.13.13"
if ! has tofu || [ "$(tofu version 2>/dev/null | awk 'NR==1{print $2}')" != "v${tofuver}" ]; then
  say "installing OpenTofu (tofu — validate/fmt in the VM; plan/apply stay on the host)…"
  case "$(uname -m)" in aarch64|arm64) tofuarch="arm64";; *) tofuarch="amd64";; esac
  tft="$(mktemp -d)"
  if curl -fsSL "https://github.com/opentofu/opentofu/releases/download/v${tofuver}/tofu_${tofuver}_linux_${tofuarch}.tar.gz" -o "$tft/t.tgz" 2>/dev/null \
     && tar -xzf "$tft/t.tgz" -C "$tft" tofu 2>/dev/null \
     && sudo install "$tft/tofu" /usr/local/bin/tofu 2>/dev/null; then
    ok "OpenTofu $tofuver"
  else
    warn "OpenTofu install failed (optional; IaC validation won't run in the VM)."
  fi
  rm -rf "$tft"
fi

# --- HashiCorp Packer (machine-image builder) — VALIDATE-ONLY in the VM ---------------------
# Same posture as tofu: `packer fmt`, `packer validate`, `packer init` are credential-free
# build-time checks and run here. `packer build` provisions real cloud images (needs cloud creds),
# so it stays on the HOST (deploy side). Pinned zip from releases.hashicorp.com + its SHA256SUMS.
PACKER_VERSION="1.16.3"
if ! has packer || [ "$(packer version 2>/dev/null | awk 'NR==1{print $2}')" != "v${PACKER_VERSION}" ]; then
  case "$(uname -m)" in aarch64|arm64) pkarch="arm64";; *) pkarch="amd64";; esac
  say "installing Packer ${PACKER_VERSION} (${pkarch}-linux; fmt/validate/init in the VM, build stays on the host)…"
  pkt="$(mktemp -d)"; pkzip="packer_${PACKER_VERSION}_linux_${pkarch}.zip"
  if curl -fsSL "https://releases.hashicorp.com/packer/${PACKER_VERSION}/${pkzip}" -o "$pkt/$pkzip" 2>/dev/null \
     && curl -fsSL "https://releases.hashicorp.com/packer/${PACKER_VERSION}/packer_${PACKER_VERSION}_SHA256SUMS" -o "$pkt/SHA256SUMS" 2>/dev/null \
     && ( cd "$pkt" && grep -E "[ *]${pkzip}\$" SHA256SUMS | sha256sum -c - >/dev/null 2>&1 ) \
     && unzip -o "$pkt/$pkzip" packer -d "$pkt" >/dev/null 2>&1 \
     && sudo install "$pkt/packer" /usr/local/bin/packer 2>/dev/null; then
    ok "Packer ${PACKER_VERSION}"
  else
    warn "Packer install failed (optional; image-template validation won't run in the VM)."
  fi
  rm -rf "$pkt"
fi

# --- kubectl (Kubernetes CLI) — CLIENT-SIDE / VALIDATE-ONLY in the VM -----------------------
# Client-side work is credential-free: `kubectl --dry-run=client`, `kubectl kustomize`, schema
# checks. Talking to a live cluster needs a kubeconfig with creds, so `apply`/`get` against real
# clusters stay on the HOST (deploy side). Official binary + vendor sha256, always the latest stable.
kver="$(curl -fsSL https://dl.k8s.io/release/stable.txt 2>/dev/null | head -1)"
kcur="$(kubectl version --client -o json 2>/dev/null | jq -r '.clientVersion.gitVersion // empty' 2>/dev/null || true)"
if ! has kubectl || { [ -n "$kver" ] && [ "$kcur" != "$kver" ]; }; then
  case "$(uname -m)" in aarch64|arm64) karch="arm64";; *) karch="amd64";; esac
  if [ -n "$kver" ]; then
    say "installing kubectl ($kver, ${karch})…"
    kt="$(mktemp -d)"
    if curl -fsSL "https://dl.k8s.io/release/${kver}/bin/linux/${karch}/kubectl" -o "$kt/kubectl" 2>/dev/null \
       && curl -fsSL "https://dl.k8s.io/release/${kver}/bin/linux/${karch}/kubectl.sha256" -o "$kt/kubectl.sha256" 2>/dev/null \
       && printf '%s  %s\n' "$(cat "$kt/kubectl.sha256")" "$kt/kubectl" | sha256sum -c - >/dev/null 2>&1 \
       && sudo install "$kt/kubectl" /usr/local/bin/kubectl 2>/dev/null; then
      ok "kubectl $kver"
    else
      warn "kubectl install failed (optional; K8S client-side checks won't run in the VM)."
    fi
    rm -rf "$kt"
  else
    warn "could not resolve the latest kubectl version (skipping)."
  fi
fi

# --- Helm (Kubernetes package manager) — TEMPLATE/LINT-ONLY in the VM -----------------------
# Credential-free: `helm template`, `helm lint`, `helm dependency build`, `helm package`.
# `helm install/upgrade` needs a cluster kubeconfig, so it stays on the HOST (deploy side).
# Tarball from get.helm.sh + its published .sha256sum; version resolved from the GitHub API.
hver="$(curl -fsSL https://api.github.com/repos/helm/helm/releases/latest 2>/dev/null | jq -r '.tag_name // empty')"
hcur="$(helm version --template '{{.Version}}' 2>/dev/null || true)"
if ! has helm || { [ -n "$hver" ] && [ "$hcur" != "$hver" ]; }; then
  case "$(uname -m)" in aarch64|arm64) harch="arm64";; *) harch="amd64";; esac
  if [ -n "$hver" ]; then
    say "installing Helm ($hver, ${harch})…"
    ht="$(mktemp -d)"; htar="helm-${hver}-linux-${harch}.tar.gz"
    if curl -fsSL "https://get.helm.sh/${htar}" -o "$ht/$htar" 2>/dev/null \
       && curl -fsSL "https://get.helm.sh/${htar}.sha256sum" -o "$ht/$htar.sha256sum" 2>/dev/null \
       && ( cd "$ht" && sha256sum -c "$htar.sha256sum" >/dev/null 2>&1 ) \
       && tar -xzf "$ht/$htar" -C "$ht" "linux-${harch}/helm" 2>/dev/null \
       && sudo install "$ht/linux-${harch}/helm" /usr/local/bin/helm 2>/dev/null; then
      ok "Helm $hver"
    else
      warn "Helm install failed (optional; chart templating/linting won't run in the VM)."
    fi
    rm -rf "$ht"
  else
    warn "could not resolve the latest Helm version (skipping)."
  fi
fi

# --- kubeconform (offline manifest validation against K8S / CRD JSON schemas) ---------------
# Credential-free: validates rendered manifests / Helm output against the K8S API schemas and
# custom CRDs (e.g. the Redis Enterprise operator's), the K8S analogue of `tofu validate`.
if ! has kubeconform; then
  kcver="v0.8.0"; case "$(uname -m)" in aarch64|arm64) kcarch="arm64";; *) kcarch="amd64";; esac
  say "installing kubeconform ${kcver} (${kcarch}-linux)…"
  kct="$(mktemp -d)"; kctar="kubeconform-linux-${kcarch}.tar.gz"
  if curl -fsSL "https://github.com/yannh/kubeconform/releases/download/${kcver}/${kctar}" -o "$kct/$kctar" 2>/dev/null \
     && curl -fsSL "https://github.com/yannh/kubeconform/releases/download/${kcver}/CHECKSUMS" -o "$kct/CHECKSUMS" 2>/dev/null \
     && ( cd "$kct" && grep -E "[ *]${kctar}\$" CHECKSUMS | sha256sum -c - >/dev/null 2>&1 ) \
     && tar -xzf "$kct/$kctar" -C "$kct" kubeconform 2>/dev/null \
     && sudo install "$kct/kubeconform" /usr/local/bin/kubeconform 2>/dev/null; then
    ok "kubeconform ${kcver}"
  else
    warn "kubeconform install failed (optional; offline manifest validation won't run in the VM)."
  fi
  rm -rf "$kct"
fi

# --- helm-docs (generate a chart's values README from templates) — Helm chart authoring -----
hdver="$(curl -fsSL https://api.github.com/repos/norwoodj/helm-docs/releases/latest 2>/dev/null | jq -r '.tag_name // empty')"
hdcur="v$(helm-docs --version 2>/dev/null | awk '{print $NF}')"
if ! has helm-docs || { [ -n "$hdver" ] && [ "$hdcur" != "$hdver" ]; }; then
  case "$(uname -m)" in aarch64|arm64) hdarch="arm64";; *) hdarch="x86_64";; esac
  if [ -n "$hdver" ]; then
    say "installing helm-docs ${hdver} (${hdarch}-linux)…"
    hdt="$(mktemp -d)"; hdtar="helm-docs_${hdver#v}_Linux_${hdarch}.tar.gz"
    if curl -fsSL "https://github.com/norwoodj/helm-docs/releases/download/${hdver}/${hdtar}" -o "$hdt/$hdtar" 2>/dev/null \
       && curl -fsSL "https://github.com/norwoodj/helm-docs/releases/download/${hdver}/checksums.txt" -o "$hdt/checksums.txt" 2>/dev/null \
       && ( cd "$hdt" && grep -E "[ *]${hdtar}\$" checksums.txt | sha256sum -c - >/dev/null 2>&1 ) \
       && tar -xzf "$hdt/$hdtar" -C "$hdt" helm-docs 2>/dev/null \
       && sudo install "$hdt/helm-docs" /usr/local/bin/helm-docs 2>/dev/null; then
      ok "helm-docs ${hdver}"
    else
      warn "helm-docs install failed (optional; chart README generation won't run in the VM)."
    fi
    rm -rf "$hdt"
  else
    warn "could not resolve the latest helm-docs version (skipping)."
  fi
fi

# --- chart-testing (ct: lint + install-test Helm charts, for chart CI) — Helm chart authoring
# `ct lint`'s yaml-lint + values-schema steps shell out to yamllint + yamale (installed below via
# uv) and to helm/kubectl (above). Its default lint config + chart schema go to /etc/ct.
# Checksum lookups in this file match the exact file name (anchored): since v3.15.0 ct's
# checksums.txt also lists `<tarball>.sbom.json`, and an unanchored grep fed both lines to
# `sha256sum -c`, which then failed on the missing .sbom.json.
ctver="$(curl -fsSL https://api.github.com/repos/helm/chart-testing/releases/latest 2>/dev/null | jq -r '.tag_name // empty')"
ctcur="$(ct version 2>/dev/null | awk '/^Version/{print $NF}')"
if ! has ct || { [ -n "$ctver" ] && [ "$ctcur" != "$ctver" ]; }; then
  case "$(uname -m)" in aarch64|arm64) ctarch="arm64";; *) ctarch="amd64";; esac
  if [ -n "$ctver" ]; then
    say "installing chart-testing (ct) ${ctver} (${ctarch}-linux)…"
    ctt="$(mktemp -d)"; cttar="chart-testing_${ctver#v}_linux_${ctarch}.tar.gz"
    if curl -fsSL "https://github.com/helm/chart-testing/releases/download/${ctver}/${cttar}" -o "$ctt/$cttar" 2>/dev/null \
       && curl -fsSL "https://github.com/helm/chart-testing/releases/download/${ctver}/checksums.txt" -o "$ctt/checksums.txt" 2>/dev/null \
       && ( cd "$ctt" && grep -E "[ *]${cttar}\$" checksums.txt | sha256sum -c - >/dev/null 2>&1 ) \
       && tar -xzf "$ctt/$cttar" -C "$ctt" 2>/dev/null \
       && sudo install "$ctt/ct" /usr/local/bin/ct 2>/dev/null; then
      sudo mkdir -p /etc/ct 2>/dev/null || true
      sudo cp "$ctt"/etc/*.yaml /etc/ct/ 2>/dev/null || true
      if has uv; then
        uv tool install yamllint >/dev/null 2>&1 || warn "yamllint install failed (ct's yaml-lint step won't run)."
        uv tool install yamale   >/dev/null 2>&1 || warn "yamale install failed (ct's values-schema step won't run)."
      fi
      ok "chart-testing (ct) ${ctver}"
    else
      warn "chart-testing install failed (optional; chart lint/install-test won't run in the VM)."
    fi
    rm -rf "$ctt"
  else
    warn "could not resolve the latest chart-testing version (skipping)."
  fi
fi

# --- task (go-task: Taskfile.yml runner — many projects' entry point: `task ci`, `task up`, …) -
# Pinned release tarball + its published task_checksums.txt (SHA-256). To bump: set taskver to
# the latest tag of github.com/go-task/task, then re-run ./03-vm-up.sh.
taskver="v3.55.0"
if ! has task || [ "v$(task --version 2>/dev/null | awk '{print $NF}' | sed 's/^v//')" != "$taskver" ]; then
  case "$(uname -m)" in aarch64|arm64) taskarch="arm64";; *) taskarch="amd64";; esac
  say "installing task ${taskver} (${taskarch}-linux)…"
  tkt="$(mktemp -d)"; tktar="task_linux_${taskarch}.tar.gz"
  if curl -fsSL "https://github.com/go-task/task/releases/download/${taskver}/${tktar}" -o "$tkt/$tktar" 2>/dev/null \
     && curl -fsSL "https://github.com/go-task/task/releases/download/${taskver}/task_checksums.txt" -o "$tkt/task_checksums.txt" 2>/dev/null \
     && ( cd "$tkt" && grep -E "[ *]${tktar}\$" task_checksums.txt | sha256sum -c - >/dev/null 2>&1 ) \
     && tar -xzf "$tkt/$tktar" -C "$tkt" task 2>/dev/null \
     && sudo install "$tkt/task" /usr/local/bin/task 2>/dev/null; then
    ok "task ${taskver}"
  else
    warn "task install failed (optional; run Taskfile targets by hand)."
  fi
  rm -rf "$tkt"
fi

# --- kind (Kubernetes IN Docker: a throwaway local cluster on the VM's own Docker) -----------
# A KinD cluster lives entirely inside the VM (nodes are Docker containers on the Colima engine),
# so its kubeconfig grants nothing outside the VM: `kind create cluster`, then kubectl/helm
# against THAT cluster, is fine here. Remote/cloud clusters stay host-side. Pinned binary + its
# published .sha256sum. To bump: set kindver to the latest tag of github.com/kubernetes-sigs/kind.
kindver="v0.33.0"
if ! has kind || [ "$(kind version 2>/dev/null | awk '{print $2}')" != "$kindver" ]; then
  case "$(uname -m)" in aarch64|arm64) kindarch="arm64";; *) kindarch="amd64";; esac
  say "installing kind ${kindver} (${kindarch}-linux)…"
  kdt="$(mktemp -d)"; kdbin="kind-linux-${kindarch}"
  if curl -fsSL "https://github.com/kubernetes-sigs/kind/releases/download/${kindver}/${kdbin}" -o "$kdt/$kdbin" 2>/dev/null \
     && curl -fsSL "https://github.com/kubernetes-sigs/kind/releases/download/${kindver}/${kdbin}.sha256sum" -o "$kdt/${kdbin}.sha256sum" 2>/dev/null \
     && ( cd "$kdt" && sha256sum -c "${kdbin}.sha256sum" >/dev/null 2>&1 ) \
     && sudo install "$kdt/$kdbin" /usr/local/bin/kind 2>/dev/null; then
    ok "kind ${kindver}"
  else
    warn "kind install failed (optional; local KinD clusters won't run in the VM)."
  fi
  rm -rf "$kdt"
fi

# --- Go toolchain (official tarball — apt lags; go.dev/VERSION is always the latest stable) --
gover="$(curl -fsSL 'https://go.dev/VERSION?m=text' 2>/dev/null | head -1)"
gocur="$(go env GOVERSION 2>/dev/null || /usr/local/go/bin/go env GOVERSION 2>/dev/null || true)"
if ! has go && [ ! -x /usr/local/go/bin/go ] || { [ -n "$gover" ] && [ "$gocur" != "$gover" ]; }; then
  case "$(uname -m)" in aarch64|arm64) goarch="arm64";; *) goarch="amd64";; esac
  if [ -n "$gover" ]; then
    say "installing Go ($gover)…"
    gt="$(mktemp -d)"
    if curl -fsSL "https://go.dev/dl/${gover}.linux-${goarch}.tar.gz" -o "$gt/go.tgz" 2>/dev/null \
       && sudo rm -rf /usr/local/go \
       && sudo tar -C /usr/local -xzf "$gt/go.tgz" 2>/dev/null; then
      # shellcheck disable=SC2016  # $PATH/$HOME are meant to stay literal — they expand at login
      printf 'export PATH=$PATH:/usr/local/go/bin:$HOME/go/bin\n' | sudo tee /etc/profile.d/go.sh >/dev/null
      ok "Go $gover (/usr/local/go)"
    else
      warn "Go install failed (optional)."
    fi
    rm -rf "$gt"
  else
    warn "could not resolve the latest Go version (skipping)."
  fi
fi

# --- Rust toolchain (rustup — the canonical installer; installs the current stable) ---------
if ! has cargo && ! has rustc; then
  say "installing Rust (rustup, stable)…"
  if curl --proto '=https' --tlsv1.2 -fsSL https://sh.rustup.rs 2>/dev/null | sh -s -- -y --profile default --no-modify-path >/dev/null 2>&1; then
    # System profile.d entry so every login shell (zsh/bash) picks up ~/.cargo/bin per user.
    # shellcheck disable=SC2016  # $HOME is meant to stay literal — it expands at login
    printf '[ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"\n' | sudo tee /etc/profile.d/cargo.sh >/dev/null
    ok "Rust (rustup) — rustc/cargo/clippy/rustfmt in ~/.cargo/bin"
  else
    warn "Rust install failed (optional)."
  fi
elif has rustup; then
  rustup update stable >/dev/null 2>&1 || true   # keep stable current (no-op when it is)
fi

# --- .NET SDK (Microsoft dotnet-install.sh; --channel LTS = latest LTS, no version pin) ------
# dotnet-install.sh skips an SDK that's already installed, so running it every time only downloads a
# newer LTS SDK when there is one (a new LTS line installs side by side; `dotnet` picks the newest).
dotnet_cur="$(dotnet --version 2>/dev/null || true)"
if has curl; then
  [ -n "$dotnet_cur" ] || say "installing .NET SDK (LTS)…"
  dt="$(mktemp -d)"
  if curl -fsSL https://dot.net/v1/dotnet-install.sh -o "$dt/dotnet-install.sh" 2>/dev/null \
     && chmod +x "$dt/dotnet-install.sh" \
     && sudo "$dt/dotnet-install.sh" --channel LTS --install-dir /usr/local/dotnet --no-path >/dev/null 2>&1; then
    # shellcheck disable=SC2016  # $PATH is meant to stay literal — it expands at login
    printf 'export DOTNET_ROOT=/usr/local/dotnet\nexport DOTNET_CLI_TELEMETRY_OPTOUT=1\nexport PATH=$PATH:/usr/local/dotnet\n' \
      | sudo tee /etc/profile.d/dotnet.sh >/dev/null
    dotnet_new="$(/usr/local/dotnet/dotnet --version 2>/dev/null || true)"
    if [ "$dotnet_new" != "$dotnet_cur" ]; then ok ".NET SDK ${dotnet_new} (LTS, /usr/local/dotnet)${dotnet_cur:+, was $dotnet_cur}"; fi
  else
    warn ".NET SDK install failed (optional)."
  fi
  rm -rf "$dt"
fi

# --- obscura (stealth headless browser for AI agents/scraping — prebuilt Rust binary, no npm) --
# FALLBACK for web research when a site blocks/filters normal fetch, or for JS-heavy pages. Prebuilt
# binary (no build, no npm, no curl|bash). VM-only on purpose: it runs untrusted page JS via V8, so
# the isolated VM is the right place. Ships its own MCP server, registered by 30-mcp.sh.
# PINNED to an exact version + SHA256 — obscura is a third-party project and publishes no checksums,
# so we verify the bytes before installing. To bump: set OBSCURA_VERSION and recompute both SHA256s
# (`shasum -a 256 obscura-<arch>-linux-stealth.tar.gz`). The notifier below flags newer releases.
# The pin is the desired state: a VM with another installed version is upgraded/downgraded to it.
OBSCURA_VERSION="0.2.9"
OBSCURA_SHA256_AARCH64="9095f97a6d6c6dfed88a95bc8ee2eb91d2a7d002dbe9f25d64d511a7cc7657ea"
OBSCURA_SHA256_X86_64="4404ed0ca6f96152a1f57aae2dc3dd41e138da16ac5182d03cdec97a2de28d2f"
if ! has obscura || [ "$(obscura --version 2>/dev/null | awk 'NR==1{print $2}')" != "$OBSCURA_VERSION" ]; then
  case "$(uname -m)" in
    aarch64|arm64) obarch="aarch64"; obsha="$OBSCURA_SHA256_AARCH64" ;;
    *)             obarch="x86_64";  obsha="$OBSCURA_SHA256_X86_64" ;;
  esac
  say "installing obscura ${OBSCURA_VERSION} (stealth headless browser, ${obarch}-linux)…"
  ot="$(mktemp -d)"
  url="https://github.com/h4ckf0r0day/obscura/releases/download/v${OBSCURA_VERSION}/obscura-${obarch}-linux-stealth.tar.gz"
  if curl -fsSL "$url" -o "$ot/o.tgz" 2>/dev/null; then
    got="$(sha256sum "$ot/o.tgz" 2>/dev/null | awk '{print $1}')"
    if [ "$got" != "$obsha" ]; then
      warn "obscura SHA256 mismatch (got ${got:-none}, want $obsha) — NOT installing (tampering or stale pin)."
    elif tar -xzf "$ot/o.tgz" -C "$ot" 2>/dev/null; then
      obin="$(find "$ot" -type f -name obscura 2>/dev/null | head -1)"
      # Recent releases also ship an obscura-worker helper next to the binary; install it alongside.
      owk="$(find "$ot" -type f -name obscura-worker 2>/dev/null | head -1)"
      if [ -n "$owk" ]; then sudo install "$owk" /usr/local/bin/obscura-worker 2>/dev/null || warn "obscura-worker install failed"; fi
      if [ -n "$obin" ] && sudo install "$obin" /usr/local/bin/obscura 2>/dev/null; then
        ok "obscura ${OBSCURA_VERSION} installed ($(/usr/local/bin/obscura --version 2>/dev/null | head -1))"
      else
        warn "obscura binary not found in tarball / install failed (skipping)."
      fi
    else
      warn "obscura extract failed (skipping)."
    fi
  else
    warn "obscura download failed (optional; stealth-browser fallback unavailable)."
  fi
  rm -rf "$ot"
fi
# obscura update notifier — warn (never auto-update) when a newer release than the pin exists, so the
# maintainer reviews the changelog and bumps OBSCURA_VERSION + the two SHA256s above deliberately.
if has curl && has jq; then
  obs_latest="$(curl -fsSL https://api.github.com/repos/h4ckf0r0day/obscura/releases/latest 2>/dev/null | jq -r '.tag_name // empty' | sed 's/^v//')"
  if [ -n "$obs_latest" ] && [ "$obs_latest" != "$OBSCURA_VERSION" ]; then
    warn "obscura $obs_latest is available (pinned: $OBSCURA_VERSION). Review it, then bump OBSCURA_VERSION + the two SHA256 pins in scripts/vm-provision.sh."
  fi
fi

# --- skills + global config + MCP + plugins: reuse the mounted kit (OS-agnostic steps) -----
if [[ -n "$KIT" && -d "$KIT" ]]; then
  say "installing skills + global config + MCP + plugins from the kit…"
  AUTO_YES=1 bash "$KIT/scripts/20-skills.sh"        || warn "skills step issues"
  AUTO_YES=1 bash "$KIT/scripts/50-global-config.sh" || warn "config step issues"
  AUTO_YES=1 bash "$KIT/scripts/30-mcp.sh" >/dev/null 2>&1 || warn "MCP registration issues"
  AUTO_YES=1 bash "$KIT/scripts/40-plugins.sh" >/dev/null 2>&1 || warn "plugin install issues (e.g. superpowers)"
else
  warn "kit dir not found ($KIT) — skipped skills/config (is ~/Projects mounted?)."
fi

# --- kit host-utility commands on PATH: vm-clean + skill-activate + skills-update --------------
# vm-clean reclaims space on the small root FS; skill-activate powers per-project /skills-review;
# skills-update refreshes all global skills to their latest upstream on demand.
if [[ -n "$KIT" && -f "$KIT/scripts/vm-clean.sh" ]]; then
  sudo ln -sfn "$KIT/scripts/vm-clean.sh" /usr/local/bin/vm-clean && ok "linked 'vm-clean'"
fi
if [[ -n "$KIT" && -f "$KIT/scripts/skill-activate.sh" ]]; then
  sudo ln -sfn "$KIT/scripts/skill-activate.sh" /usr/local/bin/skill-activate && ok "linked 'skill-activate'"
fi
if [[ -n "$KIT" && -f "$KIT/scripts/skills-update.sh" ]]; then
  sudo ln -sfn "$KIT/scripts/skills-update.sh" /usr/local/bin/skills-update && ok "linked 'skills-update'"
fi

# --- pre-mark onboarding so the FIRST interactive `claude` skips the login/theme wizard ----
# Auth comes from the CLAUDE_CODE_OAUTH_TOKEN that `ccvm` injects; without this flag the
# first interactive run shows the onboarding (login method + theme) even when authenticated.
cc_json="$HOME/.claude.json"
[[ -f "$cc_json" ]] || echo '{}' > "$cc_json"
if has jq; then
  tmp="$(mktemp)"
  if jq '.hasCompletedOnboarding=true | .theme=(.theme // "dark")' "$cc_json" > "$tmp" 2>/dev/null; then
    mv "$tmp" "$cc_json" && ok "onboarding pre-marked (first interactive run skips login/theme; theme=dark)"
  else
    rm -f "$tmp"; warn "could not patch ~/.claude.json — first interactive run will show onboarding."
  fi
fi

# --- VM settings profile: the VM is the security boundary, so it runs the OPPOSITE posture to the
#     host — NO inner Bash sandbox (unless an org policy forces it, see the bubblewrap block) + full autonomy via a BROAD allow-list (all Bash, file edits,
#     WebSearch/WebFetch, the MCP servers). settings.json sets defaultMode=acceptEdits as a fallback,
#     but `ccvm` launches Claude with `--permission-mode auto` (the CLI flag overrides defaultMode),
#     so `auto` is the actual posture of the primary workflow. Result: no authorization prompts,
#     without relying on the buggy --dangerously-skip-permissions flag. We write a REAL
#     ~/.claude/settings.json = (kit base * VM overlay) with the two allow-lists UNIONED, REGENERATED
#     every run so it stays in sync with the kit; the macOS host keeps the symlinked, locked-down profile.
base="$KIT/claude-config/settings.json"
overlay="$KIT/claude-config/settings.vm.json"
us="$HOME/.claude/settings.json"
if has jq && [[ -f "$base" && -f "$overlay" ]]; then
  tmp="$(mktemp)"
  if jq -s '(.[0].permissions.allow // []) as $ba | (.[1].permissions.allow // []) as $oa
            | (.[0] * .[1]) | .permissions.allow = (($ba + $oa) | unique)' \
        "$base" "$overlay" > "$tmp" 2>/dev/null; then
    rm -f "$us"; mv "$tmp" "$us"
    ok "VM settings profile written (kit posture: sandbox off + broad allow-list; an org policy can still force the sandbox on; refreshed each run)"
  else
    rm -f "$tmp"; warn "could not build VM settings.json — keeping the symlinked host profile."
  fi
fi

# --- usage gauge -----------------------------------------------------------
if has uv; then uv tool install claude-monitor >/dev/null 2>&1 || uv tool upgrade claude-monitor >/dev/null 2>&1 || true; fi

# --- monitoring stack (Grafana) lives in the VM (no second VM) -------------
otel="$HOME/claude-code-otel"
if [[ -d "$otel/.git" ]]; then
  ok "claude-code-otel already cloned ($otel)"
elif git clone --depth 1 https://github.com/ColeMurray/claude-code-otel.git "$otel" >/dev/null 2>&1; then
  ok "claude-code-otel cloned ($otel)"
else
  warn "could not clone claude-code-otel."
fi

ok "VM provisioned."
printf '  Authenticate once on the HOST:  ./04-vm-auth.sh   (claude setup-token -> host-only token; ccvm injects it)\n'
printf '  Grafana:      cd %s && make up   -> http://localhost:3000 on your Mac\n' "$otel"

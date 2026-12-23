# cloud-dev-bootstrap

Reusable, idempotent bootstrap for a private Ubuntu 24.04 LTS cloud development environment powered by **Tailscale**, **T3 Code (`v0.1.14`)**, **Rex**, and optional **OpenCode (`v2.4.5`)**. Works on both **Google Antigravity VMs** and standard **Ubuntu 24.04 VPSes** (such as Hetzner Cloud).

## Security Model

- **No public ports**:
  - **T3 Code** uses `t3 up --lan --no-connect --yes` to install the background service. Before that command, bootstrap writes a systemd user override with `T3CODE_HOST=<tailscale-ip>` and the configured port. The explicit address limits access to the tailnet. With `T3_CONNECT=true`, the override uses `127.0.0.1` for the optional relay. Bootstrap checks that the listener uses only the configured address.
  - **OpenCode** (optional, `INSTALL_OPENCODE=true`) binds exclusively to the machine's dynamic Tailscale IPv4 address (`tailscale ip -4`), never `0.0.0.0`.
  - **Rex** runs as a personal server listening only on local Unix domain sockets (`/run/user/<uid>/rex`), reached remotely over Tailscale SSH (`ssh://<user>@<tailscale-ip>`) with zero public TCP listeners.
- **No `--remote` tunnels or Tailscale Funnel**:
  - T3 Code pairing rewrites links to your Tailscale IPv4 (`./pair.sh`) or uses private Tailscale HTTPS (`t3 pair --tailscale`). **Never** enable Tailscale Funnel, which would expose T3 Code to the public internet.
  - OpenCode pairing (when enabled) always uses `opencode pair --url "http://${TS_IP}:${PORT}"` (never `--remote`).
- **No committed secrets or state**: `.gitignore` excludes `.env*`, keys, tokens, `tailscaled.state`, `.opencode/`, `.t3/`, `.rex/`, `.config/rex/`, `.local/state/rex/`, `server-runtime.json`, databases, and logs.
  - T3 Code uses one-time pairing links/tokens (no static password); pairing tokens are never logged by `bootstrap.sh` or `status.sh`.
  - OpenCode `2.4.5` (when enabled) generates a service password on first install, which `bootstrap.sh` preserves unless `OPENCODE_ROTATE_PASSWORD=true` is set; if unset, `bootstrap.sh` generates a random 24-character alphanumeric password without ever printing it.
- **Explicit allowlist in status output**: `status.sh` prints only explicitly allowlisted non-sensitive fields (`service.installed`, `service.installedVersion`, `connect.enabled`, and `lan.enabled` for T3 Code; `hostname`, `port`, and password state for OpenCode when installed; `state`, `pid`, `server_version`, `sessions`, `exit_empty`, and `tailscale.state` for Rex). It never prints tokens, passwords, or secrets.
- **Auth enforcement verification**: Both `bootstrap.sh` and `status.sh` verify unauthenticated health endpoints and confirm that unauthenticated requests to genuine protected API endpoints are rejected with HTTP `401` or `403`:
  - T3 Code: `GET /.well-known/t3/environment` -> `200`, `GET /api/orchestration/shell` -> `401`/`403` (returns `200` with a valid bearer token from `t3 auth session issue`)
  - OpenCode (when enabled): `GET /` -> `200`, `GET /api/session` -> `401`/`403`
- **Chromium sandboxing preserved**: On Ubuntu 24.04 LTS, T3 Code's built-in browser setup uses the official `t3 browser setup` (AppArmor profile + required fonts/libs) rather than disabling Chromium sandboxing (`T3CODE_SERVER_BROWSER_SANDBOX=0`). Never run T3 Code as root.
- **No lifecycle bypasses**: Respects the host VM's normal lifecycle and controls.

## Components

| File | Purpose |
| --- | --- |
| [`.gitignore`](.gitignore) | Excludes secrets (`.env*`, `*.key`, `*.pem`, `*.token`, `*.secret`), runtime state (`tailscaled.state`, `.opencode/`, `.t3/`, `.rex/`, `.config/rex/`, `.local/state/rex/`, `.muse/`, `.codex/`, `.claude/`, `.config/glab-cli/`, `server-runtime.json`), databases (`*.db`, `*.sqlite*`), and `*.log`. |
| [`bootstrap.sh`](bootstrap.sh) | Idempotent setup script: validates `T3_PORT` and `OPENCODE_PORT` (and rejects identical ports when both are enabled), ensures `~/.local/bin` is on `PATH` (persisted in `~/.profile` and `~/.bashrc`) and creates `DEV_DIR` (`~/dev`), installs missing base dev tools (`curl`, `git`, `jq`, `tmux`, `fzf`, `openssl`, `iproute2`, `gnupg`, plus optional `glab` gated by `INSTALL_GLAB`) and Node.js 22 LTS, installs/starts Tailscale (`--ssh` enabled by default, optional `--hostname`), installs and configures exact-pinned T3 Code `v0.1.14` by default (gated by `INSTALL_T3`, enabling systemd user lingering via `loginctl enable-linger`, writing `~/.config/systemd/user/t3code.service.d/override.conf` for private-only `T3CODE_HOST` + `T3CODE_PORT`, and optional `t3 browser setup`), optionally installs and configures pinned `@opencode/cli@2.4.5` (opt-in via `INSTALL_OPENCODE=true`), installs Rex Linux server (gated by `INSTALL_REX`, installing via `https://pkgs.superlogical.com/rex/install.sh` and running `rex server install` when not already running), installs Muse, Codex, Claude Code, and Antigravity by default, avoids unnecessary restarts of healthy services, enforces exact bind-address socket checks (rejecting `0.0.0.0`/`[::]`), and verifies HTTP health + unauthenticated `401`/`403` rejection. |
| [`status.sh`](status.sh) | Read-only diagnostics: OS/arch, uptime, CPU/RAM/disk, `tailscaled` state, Tailscale IPv4/IPv6 + `tailscale status`, T3 Code version/`t3code.service` active & enabled state/user linger state/allowlisted `t3 status --json` fields/exact-bind socket/`/.well-known/t3/environment`/`/api/orchestration/shell` auth check, OpenCode version/service/allowlisted config/exact-bind socket/HTTP/auth check (when installed), `muse`/`codex`/`claude`/`agy`/`glab` CLI binary/version checks, and Rex version + allowlisted `rex server status` summary (`state`, `pid`, `server_version`, `sessions`, `exit_empty`, `tailscale.state`). Never prints secrets or tokens. |
| [`pair.sh`](pair.sh) | Accepts optional target `t3` (default) or `opencode`. For `t3`, runs `t3 pair --ttl "${T3_PAIR_TTL:-15m}"`, parses `Token:`, and prints the Tailscale-rewritten Browser URL (`http://<ts-ip>:<port>/pair#token=<token>`), `t3code://pair?pairingUrl=...` app link, and token. For `opencode`, generates a local one-time pairing URL over Tailscale (`--url`, never `--remote`). |
| [`clone.sh`](clone.sh) | Interactive multi-select repository cloner into `DEV_DIR` (default `~/dev`): detects authenticated `gh` (GitHub) and/or `glab` (GitLab) CLIs, fetches available repos live prefixed with `[github]` / `[gitlab]`, presents an `fzf --multi` picker (or numbered fallback when `fzf` is missing), and clones selected repos into `${DEV_DIR}/<repo-name>` while skipping existing directories. |
| [`.github/workflows/lint.yml`](.github/workflows/lint.yml) | Verifies executable permissions (`test -x`), runs `bash -n` individually on each script, and runs `shellcheck` on `bootstrap.sh`, `status.sh`, `pair.sh`, and `clone.sh` on every push and pull request to `main`. |

## Bootstrapping a Fresh Machine

```bash
git clone https://github.com/jforaker/cloud-dev-bootstrap.git
cd cloud-dev-bootstrap
./bootstrap.sh
```

### Environment Variables

#### Tailscale
- `TAILSCALE_SSH` — Pass `--ssh` to `tailscale up` (default: `true`)
- `TAILSCALE_HOSTNAME` — Optional Tailscale device hostname passed via `--hostname` (default: unset, uses machine hostname)

#### T3 Code (default)
- `INSTALL_T3` — Install, configure, and verify T3 Code (default: `true`)
- `T3CODE_VERSION` — Exact T3 Code CLI version to install and verify via `https://t3.codes/install.sh` (default: `0.1.14`)
- `T3_PORT` — T3 Code listen port, `1–65535` (default: `3773`; written alongside private `T3CODE_HOST` in `~/.config/systemd/user/t3code.service.d/override.conf`)
- `T3_CONNECT` — Pass `--connect` instead of `--no-connect` to `t3 up` to enable T3 Connect relay access (default: `false`; when `true`, binds `T3CODE_HOST=127.0.0.1` so T3 Connect's local tunnel reaches loopback without exposing public NICs)
- `T3_BROWSER_SETUP` — Set to `true` to run `t3 browser setup` for Ubuntu 24.04 Chromium sandboxing + fonts/libs (default: `false`)
- `T3_FORCE_RESTART` — Set to `true` to apply deferred T3 version or access changes and restart an active service (default: `false`)
- `T3_HEALTH_PATH` — Unauthenticated health endpoint checked for HTTP `200` (default: `/.well-known/t3/environment`)
- `T3_AUTH_CHECK_PATH` — Protected API path checked for `401`/`403` without credentials (default: `/api/orchestration/shell`)
- `T3_PAIR_TTL` — Pairing token TTL passed to `t3 pair --ttl` by `./pair.sh` / `./pair.sh t3` (default: `15m`)

#### OpenCode (optional)
- `INSTALL_OPENCODE` — Install, configure, and verify OpenCode (default: `false`; opt in with `INSTALL_OPENCODE=true ./bootstrap.sh`)
- `OPENCODE_VERSION` — `@opencode/cli` version to install (default: `2.4.5`)
- `OPENCODE_PORT` — OpenCode listen port, `1–65535` (default: `49374`)
- `OPENCODE_AUTH_CHECK_PATH` — Protected API path checked for `401`/`403` without credentials (default: `/api/session`)
- `OPENCODE_ROTATE_PASSWORD` — Set to `true` to rotate an already-configured OpenCode service password (default: `false`)
- `OPENCODE_FORCE_RESTART` — Set to `true` to restart OpenCode even when config is unchanged (default: `false`)

#### Rex & Workspace
- `INSTALL_REX` — Install and verify the Rex Linux server via `https://pkgs.superlogical.com/rex/install.sh`, enable user lingering, and run `rex server install` if not already running (default: `true`; preserves active Rex sessions on re-runs)
- `DEV_DIR` — Development workspace directory created during bootstrap and targeted by `./clone.sh` (default: `~/dev`)

#### Provider CLIs
- `INSTALL_MUSE` — Install and verify the Muse Code CLI (`muse`) via `https://dev.meta.ai/install.sh` (default: `true`; installs to `~/.local/bin/muse`; `muse login` remains interactive)
- `INSTALL_CODEX` — Install and verify the Codex CLI (`codex`) via `https://chatgpt.com/codex/install.sh` (default: `true`; installs to `~/.local/bin/codex`; `codex login --device-auth` remains interactive)
- `INSTALL_CLAUDE` — Install and verify the Claude Code CLI (`claude`) via `https://claude.ai/install.sh` (default: `true`; installs to `~/.local/bin/claude`, so auto-updates work without root; `claude auth login` remains interactive)
  - Earlier versions of this script installed Codex and Claude Code with `sudo npm install -g`, which blocks self-updates. Rerunning `bootstrap.sh` installs the user-level versions; it then prints the command to remove each old npm copy.

- `INSTALL_ANTIGRAVITY` — Install Google Antigravity CLI (`agy`) from Google’s Linux installer (default: `true`; set `INSTALL_ANTIGRAVITY=false` to skip). Google’s installer tracks the current release and provides no exact-version flag. Bootstrap keeps working existing installs and checks the minimum for T3 Code v0.1.14.

#### GitLab CLI
- `INSTALL_GLAB` — Install and verify the GitLab CLI (`glab`) from the official GitLab `.deb` release and configure `git` credential helper for `https://gitlab.com` (default: `true`; `glab auth login` remains interactive)
- `GLAB_VERSION` — GitLab CLI (`glab`) version to install (default: `1.135.0`)

If Tailscale needs authentication, bootstrap runs `tailscale up` with a five-minute window to complete the displayed sign-in. A normal rerun preserves running T3 Code, OpenCode, and Rex sessions. For T3 Code, systemd takes the updated bind and provider PATH at the next start. To migrate an active service to the new T3 access flags or apply a deferred version change, run `T3_FORCE_RESTART=true ./bootstrap.sh` when agent turns can be interrupted.

If a download or package installation fails, check the operation named in the error. Verify DNS and outbound access to that service, switch to Ethernet if Wi-Fi is unreliable, and rerun with the same options. Downloads use bounded retries, and bootstrap checks which components are already installed before resuming.

Bootstrap checks that the T3 user unit is enabled and that user lingering is on. At boot, the unit waits for the Tailscale address before binding. After the next planned reboot, run `./status.sh` over Tailscale to confirm the service is active and enabled, lingering is on, and the socket, health, and authentication checks pass.

Check health at any time:

```bash
./status.sh
```

## Connecting from iPhone / Mac

1. **Join your tailnet**: Install and sign in to the Tailscale app on your iPhone or Mac using the same tailnet.
2. **Pair with T3 Code (Tailscale direct HTTP, default)**:
   ```bash
   ./pair.sh           # equivalent to: ./pair.sh t3
   # Or with a custom TTL:
   T3_PAIR_TTL=30m ./pair.sh
   ```
   This prints:
   - **Browser URL**: `http://<tailscale-ip>:<port>/pair#token=<token>` — open directly in a browser on any tailnet device.
   - **App Link**: `t3code://pair?pairingUrl=...` — opens directly in the T3 Code desktop or mobile app.
   - **Token**: raw one-time pairing token for manual entry.
3. **Optional: Pair with OpenCode** (if installed with `INSTALL_OPENCODE=true ./bootstrap.sh`):
   ```bash
   ./pair.sh opencode
   ```
   Open the one-time `http://<tailscale-ip>:49374/...` pairing link on your iPhone or Mac while connected to Tailscale.
4. **Optional: Tailscale HTTPS for T3 Code (private to your tailnet, never Funnel)**:
   If you want HTTPS (for example, to pair from the hosted `app.t3.codes` web client or browsers requiring secure contexts) while staying strictly inside your tailnet, enable MagicDNS and HTTPS certificates in your Tailscale admin console and run:
   ```bash
   t3 pair --tailscale
   ```
   This uses private `tailscale serve` over your tailnet. **Do not** run `tailscale funnel` — Funnel exposes the endpoint to the public internet.
5. **Optional: T3 Connect (relay access outside your tailnet)**:
   By default `bootstrap.sh` passes `--no-connect` so T3 Code is reachable only over your tailnet. If you want relay-based access from devices without Tailscale, either re-run with `T3_CONNECT=true ./bootstrap.sh` or run:
   ```bash
   t3 up --connect
   ```
   Follow the printed link to sign in to your T3 Connect account. Consider enabling **Require approval for new devices** in T3 Code settings.
6. **Connect Rex over Tailscale SSH** (Rex for Mac / iPhone / iPad or `rex` CLI):
   In Rex (**Add Remote Host…**), enter:
   ```text
   ssh://<user>@<tailscale-ip>
   ```
   Or from the `rex` CLI on your Mac:
   ```bash
   rex -S ssh://<user>@<tailscale-ip> ls
   ```
   Rex connects over Tailscale SSH to your personal Unix-socket Rex server without opening any public ports.
7. **Connect over Tailscale SSH** (Mac / terminal):
   ```bash
   ssh <user>@<tailscale-hostname-or-ip>
   ```
   Because `tailscale up --ssh` is enabled by default, Tailscale handles SSH authentication via your tailnet ACLs without opening port 22 publicly.

## Cloning Repositories into `~/dev` (`./clone.sh`)

After authenticating with GitHub (`gh auth login`) and/or GitLab (`glab auth login`), run `./clone.sh` to interactively pick and clone repositories into `DEV_DIR` (defaults to `~/dev`):

```bash
# Authenticate one or both forge CLIs first (if not already signed in):
gh auth login
glab auth login

# Launch the interactive multi-select repo picker (fzf --multi, or numbered fallback):
./clone.sh

# Optional: override target directory or per-forge fetch limit:
DEV_DIR=~/projects REPO_LIMIT=200 ./clone.sh
```

- Detects which forge CLIs (`gh`, `glab`) are currently authenticated and fetches available repositories live (never hardcoding repo names or credentials).
- Entries are prefixed with `[github]` or `[gitlab]`; use `TAB` in `fzf` to multi-select and `ENTER` to clone.
- Selected repositories are cloned into `${DEV_DIR}/<repo-name>`, automatically skipping any target directory that already exists.

## T3 Code Browser Setup on Ubuntu 24.04

Ubuntu 24.04 restricts unprivileged user namespaces via AppArmor, which blocks Chromium's sandbox unless an AppArmor profile is installed. Rather than disabling Chromium sandboxing (do **not** set `T3CODE_SERVER_BROWSER_SANDBOX=0` or `--no-sandbox` on a standard Ubuntu 24.04 host), use T3 Code's official host setup:

```bash
# During bootstrap:
T3_BROWSER_SETUP=true ./bootstrap.sh

# Or run standalone later:
t3 browser setup
```

`t3 browser setup` installs the AppArmor profile for Chromium's sandbox along with required shared libraries and fonts so T3 Code's built-in browser runs fully sandboxed as your normal (non-root) user.

## Connecting Model Providers & Credential Storage

`bootstrap.sh` automatically installs the **Codex** (`codex`), **Claude Code** (`claude`), **Muse** (`muse`), and **Antigravity** (`agy`) CLIs by default (unless disabled via `INSTALL_*=false`), and optionally **OpenCode** when `INSTALL_OPENCODE=true`. Authenticate coding-agent and model providers interactively on the host after bootstrapping (or via **Settings → Providers** inside T3 Code)—credentials are never stored or automated by `bootstrap.sh`:

- **Codex** (OpenAI):
  ```bash
  codex login --device-auth
  ```
- **Claude** (Claude Code / Anthropic):
  ```bash
  claude auth login
  ```
- **Antigravity**:
  1. Open **Settings → Providers → Antigravity** in T3 Code, select the environment, enable the provider, and set **Binary path** to the absolute path to `agy` shown by `./status.sh`. Bootstrap normally installs it at `~/.local/bin/agy`. T3 Code v0.1.14 requires **1.5.1+** and recommends **1.5.22+**. T3 also offers a managed runtime from the same settings screen. [T3 Code v0.1.14 Antigravity guide](https://github.com/pingdotgg/t3code/blob/v0.1.14/docs/user/providers-antigravity.md)
  2. Click **Sign in** for that T3 provider instance. Complete the Google sign-in in your browser and paste the temporary code or completion URL into T3 when prompted. T3 stores authentication separately from the terminal CLI.
  3. For standalone CLI use over SSH, run `agy login --no-browser`, open the printed URL in your local browser, and paste the authorization code into the SSH prompt. Use `agy login --status` to check that CLI session. On a graphical desktop, `agy login` opens a browser. [Google Antigravity authentication guide](https://antigravity.google/docs/install/?tab=cli)
- **Muse** (Muse Code):
  ```bash
  muse login
  ```
  Uses interactive headless device-code authentication (never store or automate Meta credentials/API keys). In T3 Code (**Settings → Providers**), if Muse Code is not auto-detected, set the **Binary path** to `~/.local/bin/muse`.
- **OpenCode** (optional, when `INSTALL_OPENCODE=true`):
  ```bash
  opencode auth login
  ```
  Follow the interactive prompts to connect OpenAI / ChatGPT, Anthropic, Gemini, or other supported providers.
- **GitLab CLI (`glab`)**:
  ```bash
  glab auth login
  ```
  Sign in interactively by choosing **HTTPS** and a GitLab Personal Access Token with `api` and `write_repository` scopes (never store or automate GitLab tokens).

Local credentials and runtime state are stored outside this git repository:

- **T3 Code**:
  - User data, SQLite DB, service env, runtime metadata: `~/.t3/` (`userdata/`, `service.env`, `server-runtime.json`)
  - Bind/port override drop-in: `~/.config/systemd/user/t3code.service.d/override.conf`
  - Repo-local `.t3/` and `server-runtime.json` are ignored by `.gitignore`
- **OpenCode** (when enabled):
  - Provider auth / runtime data: `${XDG_DATA_HOME:-~/.local/share}/opencode/auth.json` and `~/.local/share/opencode/`
  - Configuration: `${XDG_CONFIG_HOME:-~/.config}/opencode/`
  - Project-local state: `.opencode/` (ignored by `.gitignore`)
- **Other provider & GitLab CLIs**: Stored in their respective home/XDG directories (e.g. `~/.codex/`, `~/.claude/`, `~/.muse/`, `~/.config/glab-cli/`); repo-local `.codex/`, `.claude/`, `.muse/`, and `.config/glab-cli/` are ignored by `.gitignore`.

## Private Dev Server Previews Over Tailscale

To preview a local dev server (Next.js, Vite, FastAPI, etc.) privately from your iPhone or Mac without exposing it to the public internet, bind the dev server to your Tailscale IP:

```bash
TS_IP="$(tailscale ip -4 | head -n 1)"
# Examples:
npm run dev -- --host "${TS_IP}" --port 3000
python3 -m http.server 8000 --bind "${TS_IP}"
```

Then open `http://<tailscale-ip>:<port>` from any device on your tailnet.

## Recovery After VM Suspension or Deletion

- **After suspension / resume**: Run `./status.sh` to confirm `tailscaled` and `t3code.service` (and OpenCode if enabled) are active. If a service stopped or the Tailscale IP changed, re-run `./bootstrap.sh` (or `./pair.sh` / `./pair.sh opencode` if only a fresh pairing link is needed).
- **After VM deletion / fresh VM**: Clone this repo on the new machine, run `./bootstrap.sh`, complete `tailscale up`, and re-authenticate your model providers (`codex login --device-auth`, `claude auth login`, Antigravity, Muse, and `opencode auth login` if enabled).

## Migrating to a Hetzner Ubuntu 24.04 VPS (with `ufw` Locked to `tailscale0`)

For an always-on cloud dev box with persistent disk and predictable uptime:

1. Provision an Ubuntu 24.04 LTS server on Hetzner Cloud and sign in as a non-root sudo user (never run T3 Code as root).
2. Enable systemd user lingering so `t3code.service` starts at boot and survives logout:
   ```bash
   sudo loginctl enable-linger "$(id -un)"
   ```
3. Clone this repo and run `./bootstrap.sh` (optionally with `T3_BROWSER_SETUP=true`) so Tailscale SSH and T3 Code are active and verified before locking down the firewall.
4. Verify you can SSH in over Tailscale (`ssh <user>@<tailscale-ip>`).
5. Lock `ufw` down to `tailscale0` only:
   ```bash
   sudo ufw default deny incoming
   sudo ufw default allow outgoing
   sudo ufw allow in on tailscale0
   sudo ufw enable
   sudo ufw status verbose
   ```
   Optionally disable public `sshd` once Tailscale SSH is confirmed working.

## Known Google Antigravity VM Lifecycle Limitations

- **Idle suspension**: Antigravity VMs automatically suspend when idle; background services (including OpenCode, T3 Code, and dev servers) pause while suspended.
- **Undocumented timeout & retention**: Idle timeout and stopped-VM retention windows are platform-managed and not guaranteed.
- **No cross-conversation persistence**: Each conversation gets its own isolated VM; state, Tailscale registration, OpenCode auth, and T3 Code sessions do not carry over between conversations.
- **No external wake API**: A suspended VM cannot be woken externally via Tailscale or HTTP; it resumes when the conversation resumes.
- **Kernel `connmark` warning**: In some container/VM kernels, `tailscaled` may log a non-fatal `connmark` / netfilter warning; standard Tailscale connectivity and Tailscale SSH continue to work normally.

## Untested Assumptions & Verification Status

- **Fresh Hetzner Ubuntu 24.04 VPS**: End-to-end execution on a brand-new Hetzner Cloud Ubuntu 24.04 VPS (including NodeSource 22.x installation, `loginctl enable-linger`, `t3 browser setup`, `ufw` lockdown to `tailscale0`, and disabling public `sshd`) should be verified interactively before disabling public `sshd`.
- **OpenCode `service get` & auth endpoint**: `bootstrap.sh` and `status.sh` verify `@opencode/cli@2.4.5` via `opencode service get <key>` (`hostname`, `port`, `password`) and check that unauthenticated `GET /api/session` is rejected with HTTP `401` or `403`. If you override `OPENCODE_VERSION`, verify `OPENCODE_AUTH_CHECK_PATH` against that version's API.
- **T3 Code CLI & endpoints (`v0.1.14`)**: `bootstrap.sh`, `status.sh`, and `pair.sh` target T3 Code `v0.1.14` (`t3 status --json`, `t3 up --lan --no-connect --yes`, `T3CODE_HOST` + `T3CODE_PORT` via `~/.config/systemd/user/t3code.service.d/override.conf`, `t3 service restart`, `t3 pair --ttl`, `GET /.well-known/t3/environment` -> `200`, `GET /api/orchestration/shell` -> `401`/`403` unauthenticated and `200` with a valid bearer token). If you override `T3CODE_VERSION`, verify these flags and endpoints against that version.
- **Credential storage paths**: XDG paths (`~/.local/share/opencode/auth.json`, `~/.config/opencode/`, `~/.t3/`) reflect standard Linux layouts; verify on your live host if custom `XDG_*` or `--base-dir` settings are used.
- **Non-Ubuntu 24.04 / ARM64 hosts**: Scripts are written for Ubuntu 24.04 LTS (`x86_64`); other Debian/Ubuntu releases or `aarch64` VPSes are untested.
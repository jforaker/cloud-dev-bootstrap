# cloud-dev-bootstrap

Reusable, idempotent bootstrap for a private Ubuntu 24.04 LTS cloud development environment powered by **Tailscale** and **OpenCode**. Works on both **Google Antigravity VMs** and standard **Ubuntu 24.04 VPSes** (such as Hetzner Cloud).

## Security Model

- **No public ports**: OpenCode binds exclusively to the machine's dynamic Tailscale IPv4 address (`tailscale ip -4`), never `0.0.0.0`.
- **No `--remote` tunnels**: Pairing always uses `opencode pair --url "http://${TS_IP}:${PORT}"` so traffic stays strictly inside your tailnet.
- **No committed secrets or state**: `.gitignore` excludes `.env*`, keys, tokens, `tailscaled.state`, `.opencode/`, databases, and logs. OpenCode 2.4.5 automatically generates a service password on first install, which `bootstrap.sh` preserves unless `OPENCODE_ROTATE_PASSWORD=true` is set; if no password is configured, `bootstrap.sh` generates a random 24-character alphanumeric password and applies it without ever printing it.
- **Explicit allowlist in status output**: `status.sh` prints only allowlisted non-sensitive fields (`hostname`, `port`, and whether a password is `configured` / `not set`).
- **Auth enforcement verification**: Both `bootstrap.sh` and `status.sh` verify that unauthenticated requests to the protected API endpoint (`/api/session` by default) are rejected with HTTP `401` or `403`.
- **No lifecycle bypasses**: Respects the host VM's normal lifecycle and controls.

## Components

| File | Purpose |
| --- | --- |
| [`.gitignore`](.gitignore) | Excludes secrets (`.env*`, `*.key`, `*.pem`, `*.token`, `*.secret`), runtime state (`tailscaled.state`, `.opencode/`), databases (`*.db`, `*.sqlite*`), and `*.log`. |
| [`bootstrap.sh`](bootstrap.sh) | Idempotent setup script: validates port, verifies OS/arch, installs missing base dev tools (`curl`, `git`, `jq`, `tmux`, `openssl`, `iproute2`, `gnupg`) and Node.js 22 LTS, installs/starts Tailscale (`--ssh` enabled by default, optional `--hostname`), installs pinned `@opencode/cli@2.4.5` (handling npm 12+ `--allow-scripts`), configures OpenCode on the Tailscale IP + port (`49374` default) while preserving existing password/auth/running sessions unless rotation or restart is requested, verifies socket + HTTP `200` + unauthenticated API rejection (`401`/`403`), and prints a local one-time pairing URL. |
| [`status.sh`](status.sh) | Read-only diagnostics: OS/arch, uptime, CPU/RAM/disk, `tailscaled` state, Tailscale IPv4/IPv6 + `tailscale status`, OpenCode version, service status, allowlisted service config (`hostname`, `port`, password state), `ss -tlnp` socket check, HTTP `/` status, and unauthenticated API rejection check. |
| [`pair.sh`](pair.sh) | Dynamically detects the Tailscale IPv4 and configured OpenCode port (default `49374`), validates the port, verifies `opencode service status`, and prints a fresh local one-time pairing URL (`--url`, never `--remote`). |
| [`.github/workflows/lint.yml`](.github/workflows/lint.yml) | Runs `bash -n` and `shellcheck` on `bootstrap.sh`, `status.sh`, and `pair.sh` on every push and pull request to `main`. |

## Bootstrapping a Fresh Machine

```bash
git clone https://github.com/jforaker/cloud-dev-bootstrap.git
cd cloud-dev-bootstrap
./bootstrap.sh
```

Optional environment variables:

- `OPENCODE_VERSION` — `@opencode/cli` version to install (default: `2.4.5`)
- `OPENCODE_PORT` — OpenCode listen port, `1–65535` (default: `49374`)
- `OPENCODE_AUTH_CHECK_PATH` — Protected API path checked for `401`/`403` without credentials (default: `/api/session`)
- `OPENCODE_ROTATE_PASSWORD` — Set to `true` to rotate an already-configured OpenCode service password (default: `false`)
- `OPENCODE_FORCE_RESTART` — Set to `true` to restart OpenCode even when config is unchanged (default: `false`)
- `TAILSCALE_SSH` — Pass `--ssh` to `tailscale up` (default: `true`)
- `TAILSCALE_HOSTNAME` — Optional Tailscale device hostname passed via `--hostname` (default: unset, uses machine hostname)

If Tailscale is not yet authenticated, `bootstrap.sh` runs `sudo tailscale up --ssh` and prints an authentication URL to complete in your browser. Re-running `./bootstrap.sh` is idempotent and preserves existing Tailscale auth, OpenCode password, and active sessions unless `OPENCODE_ROTATE_PASSWORD=true` or `OPENCODE_FORCE_RESTART=true` is set.

Check health at any time:

```bash
./status.sh
```

## Connecting from iPhone / Mac

1. **Join your tailnet**: Install and sign in to the Tailscale app on your iPhone or Mac using the same tailnet.
2. **Pair with OpenCode**: Run `./pair.sh` on the VM (or use the pairing URL printed at the end of `./bootstrap.sh`) and open the one-time `http://<tailscale-ip>:49374/...` pairing link on your iPhone or Mac while connected to Tailscale.
3. **Connect over Tailscale SSH** (Mac / terminal):
   ```bash
   ssh <user>@<tailscale-hostname-or-ip>
   ```
   Because `tailscale up --ssh` is enabled by default, Tailscale handles SSH authentication via your tailnet ACLs without opening port 22 publicly.

## Connecting Model Providers & Credential Storage

Authenticate model providers interactively on the machine after bootstrapping:

```bash
opencode auth login
```

Follow the interactive prompts to connect **ChatGPT / OpenAI**, **Anthropic**, **Gemini**, or other supported providers.

On Linux, OpenCode stores local credentials and configuration under the standard XDG directories (never inside this git repository):

- **Provider credentials / auth state**: `${XDG_DATA_HOME:-~/.local/share}/opencode/auth.json` (and runtime data under `~/.local/share/opencode/`)
- **Configuration**: `${XDG_CONFIG_HOME:-~/.config}/opencode/`
- **Project-local state** (if created in a repo): `.opencode/` (ignored by `.gitignore`)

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

- **After suspension / resume**: Run `./status.sh` to confirm `tailscaled` and OpenCode are active. If the service stopped or the Tailscale IP changed, re-run `./bootstrap.sh` (or `./pair.sh` if only a new pairing link is needed).
- **After VM deletion / fresh VM**: Clone this repo on the new machine, run `./bootstrap.sh`, complete `tailscale up`, and run `opencode auth login` to reconnect your model providers.

## Migrating to a Hetzner Ubuntu 24.04 VPS (with `ufw` Locked to `tailscale0`)

For an always-on cloud dev box with persistent disk and predictable uptime:

1. Provision an Ubuntu 24.04 LTS server on Hetzner Cloud.
2. Clone this repo and run `./bootstrap.sh` so Tailscale SSH is active and verified before locking down the firewall.
3. Verify you can SSH in over Tailscale (`ssh <user>@<tailscale-ip>`).
4. Lock `ufw` down to `tailscale0` only:
   ```bash
   sudo ufw default deny incoming
   sudo ufw default allow outgoing
   sudo ufw allow in on tailscale0
   sudo ufw enable
   sudo ufw status verbose
   ```
   Optionally disable public `sshd` once Tailscale SSH is confirmed working.

## Known Google Antigravity VM Lifecycle Limitations

- **Idle suspension**: Antigravity VMs automatically suspend when idle; background services (including OpenCode and dev servers) pause while suspended.
- **Undocumented timeout & retention**: Idle timeout and stopped-VM retention windows are platform-managed and not guaranteed.
- **No cross-conversation persistence**: Each conversation gets its own isolated VM; state, Tailscale registration, and OpenCode auth do not carry over between conversations.
- **No external wake API**: A suspended VM cannot be woken externally via Tailscale or HTTP; it resumes when the conversation resumes.
- **Kernel `connmark` warning**: In some container/VM kernels, `tailscaled` may log a non-fatal `connmark` / netfilter warning; standard Tailscale connectivity and Tailscale SSH continue to work normally.

## Untested Assumptions & Verification Status

- **Fresh Hetzner Ubuntu 24.04 VPS**: End-to-end execution on a brand-new Hetzner Cloud Ubuntu 24.04 VPS (including NodeSource 22.x installation, `ufw` lockdown to `tailscale0`, and disabling public `sshd`) has not yet been tested directly; verify Tailscale SSH access before enabling `ufw`.
- **OpenCode `service get` & auth endpoint**: `bootstrap.sh` and `status.sh` verify `@opencode/cli@2.4.5` via `opencode service get <key>` (`hostname`, `port`, `password`) and check that unauthenticated `GET /api/session` is rejected with HTTP `401` or `403`. If you override `OPENCODE_VERSION`, verify `OPENCODE_AUTH_CHECK_PATH` against that version's API.
- **Credential storage paths**: XDG paths (`~/.local/share/opencode/auth.json` and `~/.config/opencode/`) reflect OpenCode's standard Linux layout; verify on your live host if your environment sets custom `XDG_DATA_HOME` or `XDG_CONFIG_HOME` values.
- **Non-Ubuntu 24.04 / ARM64 hosts**: Scripts are written for Ubuntu 24.04 LTS (`x86_64`); other Debian/Ubuntu releases or `aarch64` VPSes are untested.
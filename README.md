# cloud-dev-bootstrap

Reusable, idempotent bootstrap for a private Ubuntu 24.04 LTS cloud development environment powered by **Tailscale** and **OpenCode**. Works on both **Google Antigravity VMs** and standard **Ubuntu 24.04 VPSes** (such as Hetzner Cloud).

## Security Model

- **No public ports**: OpenCode binds exclusively to the machine's dynamic Tailscale IPv4 address (`tailscale ip -4`), never `0.0.0.0`.
- **No `--remote` tunnels**: Pairing always uses `opencode pair --url "http://${TS_IP}:${PORT}"` so traffic stays strictly inside your tailnet.
- **No committed secrets or state**: `.gitignore` excludes `.env*`, keys, tokens, `tailscaled.state`, `.opencode/`, databases, and logs. `bootstrap.sh` generates a random 24-character alphanumeric password and applies it without ever printing it.
- **No lifecycle bypasses**: Respects the host VM's normal lifecycle and controls.

## Components

| File | Purpose |
| --- | --- |
| [`.gitignore`](.gitignore) | Excludes secrets (`.env*`, `*.key`, `*.pem`, `*.token`, `*.secret`), runtime state (`tailscaled.state`, `.opencode/`), databases (`*.db`, `*.sqlite*`), and `*.log`. |
| [`bootstrap.sh`](bootstrap.sh) | Idempotent setup script: verifies OS/arch, installs missing base dev tools (`curl`, `git`, `jq`, `tmux`, `openssl`, `iproute2`, `gnupg`) and Node.js 22 LTS, installs/starts Tailscale (`--ssh` enabled by default), installs `@opencode/cli` (handling npm 12+ `--allow-scripts`), configures OpenCode on the Tailscale IP + port (`49374` default) with a random 24-char password, starts/restarts the service, verifies socket + HTTP `200`, and prints a local one-time pairing URL. |
| [`status.sh`](status.sh) | Read-only diagnostics: OS/arch, uptime, CPU/RAM/disk, `tailscaled` state, Tailscale IPv4/IPv6 + `tailscale status`, OpenCode version, service status/config (password redacted), `ss -tlnp` socket check, and HTTP status check. |
| [`pair.sh`](pair.sh) | Dynamically detects the Tailscale IPv4 and configured OpenCode port (default `49374`), verifies `opencode service status`, and prints a fresh local one-time pairing URL (`--url`, never `--remote`). |

## Bootstrapping a Fresh Machine

```bash
git clone https://github.com/jforaker/cloud-dev-bootstrap.git
cd cloud-dev-bootstrap
./bootstrap.sh
```

Optional environment variables:

- `OPENCODE_PORT` — OpenCode listen port (default: `49374`)
- `TAILSCALE_SSH` — Pass `--ssh` to `tailscale up` (default: `true`)

If Tailscale is not yet authenticated, `bootstrap.sh` runs `sudo tailscale up --ssh` and prints an authentication URL to complete in your browser. Re-running `./bootstrap.sh` is safe and idempotent.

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

## Connecting Model Providers

Authenticate model providers interactively on the machine after bootstrapping:

```bash
opencode auth login
```

Follow the interactive prompts to connect **ChatGPT / OpenAI**, **Anthropic**, **Gemini**, or other supported providers. Credentials are stored locally under `~/.opencode/` (never committed to git).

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
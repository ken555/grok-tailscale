# grok-tailscale

One-line setup that joins a Grok Bot hosted computer to Ken's tailnet through an exit node and keeps it connected automatically.

## Setup (single line)

```bash
curl -fsSL https://raw.githubusercontent.com/ken555/grok-tailscale/main/setup.sh | bash
```

It asks once for the Tailscale OAuth client secret (`tskey-client-...`), saves it to `~/.tailscale/oauth-secret` (mode 600), installs `~/.tailscale/autostart.sh`, adds shell and cron hooks, and connects right away.
On a successful install it writes the repo version integer to `~/.tailscale/version`.
Re-running the line is a clean re-install; press Enter at the prompt to keep the previously saved secret.

### Non-interactive setup

Set `TAILSCALE_OAUTH_SECRET` to skip the `/dev/tty` prompt. The installer uses that value, checks that it starts with `tskey-client-`, and saves it to `~/.tailscale/oauth-secret` (mode 600). The secret is never printed.

```bash
curl -fsSL https://raw.githubusercontent.com/ken555/grok-tailscale/main/setup.sh | TAILSCALE_OAUTH_SECRET=tskey-client-... bash
```

A Grok Bot assistant can inject the same variable from a masked secret card, then run the setup line with no prompt.

> The repository must be **public** for this line to work without a GitHub token. While it is private, `raw.githubusercontent.com` returns 404 to anonymous `curl`.

## Version

Both `setup.sh` and `grok-tailscale.sh` carry the same repo-wide version near the top:

```bash
# version: 1
```

Read it with `grep -m1 '^# version:'`. `setup.sh` also stores the same integer in `VERSION` so a piped `curl | bash` install can write `~/.tailscale/version`. A successful `setup.sh` run writes that integer (and nothing else) to `~/.tailscale/version`, next to the other files under `~/.tailscale`.

**Rule:** any change to `setup.sh` or `grok-tailscale.sh` must bump the version in **both** files to the same new integer (the `# version:` line, and `VERSION=` in `setup.sh`) and add a `CHANGELOG.md` entry of the form `- Version N | YYYY-MM-DD | Delta: ...`.

Check whether an install is current by comparing the local file with the version in the raw `setup.sh`:

```bash
test "$(cat ~/.tailscale/version 2>/dev/null)" = "$(curl -fsSL https://raw.githubusercontent.com/ken555/grok-tailscale/main/setup.sh | grep -m1 '^# version:' | awk '{print $3}')" && echo current || echo outdated
```

## Files

- `setup.sh` — one-time installer (writes `~/.tailscale/autostart.sh`, `~/.tailscale/config`, and `~/.tailscale/version`).
- `grok-tailscale.sh` — the runner. `autostart.sh` first runs the cached copy (`~/.tailscale/runner.sh`) to heal the connection, then downloads the latest runner from this repo and re-runs it only if it changed.
- `CHANGELOG.md` — version history. Version 1 is the first numbered release.

## How it stays connected

- `autostart.sh` runs on shell start (`~/.profile`, `~/.bashrc`, and `~/.bash_profile` / `~/.zshrc` if present), at `@reboot`, and every 5 minutes via cron.
- The runner checks real internet egress (not just Tailscale status). If the node is logged in but has no egress, it clears the exit node and re-joins.
- A watchdog fails over from `EXIT_NODE` to `BACKUP_NODES` in order and fails back; if no exit node is reachable it relaunches `autostart.sh` immediately.

## Optional environment variables (at setup time)

| Variable | Default | Meaning |
|---|---|---|
| `TAILSCALE_OAUTH_SECRET` | (prompt) | Skip the secret prompt; must start with `tskey-client-` |
| `TS_OAUTH_SECRET` | (prompt) | Skip the secret prompt |
| `RUNNER_URL` | `https://raw.githubusercontent.com/ken555/grok-tailscale/main/grok-tailscale.sh` | Where `autostart.sh` loads the runner from |
| `EXIT_NODE` | `irvine-office-synology` | Primary exit node |
| `BACKUP_NODES` | `sunrise-vm oregon-aws` | Failover exit nodes, in order |
| `TAG` | `tag:grok` | Tailscale tag for the node |
| `PORT` | `1055` | SOCKS5/HTTP proxy port in userspace mode |
| `INTERVAL` | `30` | Watchdog check interval (seconds) |

Example: `curl -fsSL https://raw.githubusercontent.com/ken555/grok-tailscale/main/setup.sh | EXIT_NODE=sunrise-vm bash`

## Manual run and logs

```bash
~/.tailscale/autostart.sh            # re-check / heal now
tail -50 ~/.tailscale/autostart.log  # launch log
tail -50 /tmp/grok-tailscale/exitnode-watchdog.log
sudo tailscale status
curl -s https://ifconfig.me; echo    # public IP (should be the exit node's)
```

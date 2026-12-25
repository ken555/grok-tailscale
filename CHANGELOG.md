# Changelog

Every change to `setup.sh` or `grok-tailscale.sh` bumps the shared version and adds an entry here.

- Version 1 | 2026-12-25 | Delta: Add repo-wide version tracking (`# version:` in both scripts; successful `setup.sh` writes the integer to `~/.tailscale/version`) so automation can tell whether an installed copy is current.

## Pre-versioning

- 2026-12-20 | Initial scripts: `setup.sh` installer, `grok-tailscale.sh` runner, and README.
- 2026-12-20 | Non-interactive `TAILSCALE_OAUTH_SECRET` support so setup can run without a `/dev/tty` prompt.

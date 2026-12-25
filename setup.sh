#!/usr/bin/env bash
# version: 1
# setup.sh — one-time setup of Tailscale auto-launch on a Grok Bot hosted computer.
#
#   curl -fsSL https://raw.githubusercontent.com/ken555/grok-tailscale/main/setup.sh | bash
#
# What it does (all under ~/.tailscale, which survives "Update Bot's computer"):
#   0. if it was set up before: stops the watchdog and tailscaled, logs the node out, removes the old
#      files and hooks, and reinstalls Tailscale, so re-running this is always a clean re-install
#      (an existing saved secret is kept in memory so it can be reused)
#   1. uses TAILSCALE_OAUTH_SECRET when it is set and non-empty (no /dev/tty prompt); otherwise asks
#      for the Tailscale OAuth client secret. Either way it saves the secret to
#      ~/.tailscale/oauth-secret (chmod 600). Press Enter at the prompt to keep the previously saved secret
#   2. writes ~/.tailscale/config and the auto-launch script ~/.tailscale/autostart.sh
#   3. hooks autostart.sh into ~/.profile and ~/.bashrc so it runs when a shell starts
#   4. runs autostart.sh once, which downloads and runs grok-tailscale.sh from the repo
#   5. on success, writes the installed version integer to ~/.tailscale/version
#
# Optional environment at setup time:
#   TAILSCALE_OAUTH_SECRET   skip the prompt (non-interactive; must start with tskey-client-)
#   TS_OAUTH_SECRET          skip the prompt
#   RUNNER_URL        where autostart.sh loads grok-tailscale.sh from
#                     (pin a revision: https://raw.githubusercontent.com/ken555/grok-tailscale/<commit-sha>/grok-tailscale.sh)
#   EXIT_NODE, BACKUP_NODES, TAG, PORT, INTERVAL   passed to grok-tailscale.sh on every launch

set -euo pipefail

# Keep in lockstep with the `# version:` line at the top of this file and of grok-tailscale.sh.
# Piped installs (`curl ... | bash`) cannot re-read this script, so the integer is also stored here.
VERSION=1
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
  _comment_version="$(grep -m1 '^# version:' "${BASH_SOURCE[0]}" | awk '{print $3}')"
  if [ "$_comment_version" != "$VERSION" ]; then
    echo "ERROR: # version: $_comment_version does not match VERSION=$VERSION" >&2
    exit 1
  fi
  unset _comment_version
fi

REPO_RAW="https://raw.githubusercontent.com/ken555/grok-tailscale/main"
RUNNER_URL="${RUNNER_URL:-$REPO_RAW/grok-tailscale.sh}"
TS_HOME="$HOME/.tailscale"
MARK="# grok-tailscale autostart"

mkdir -p "$TS_HOME"
chmod 700 "$TS_HOME"

# Keep the previously saved secret in memory so a re-run can reuse it (never printed or logged).
SAVED_SECRET=""
[ -s "$TS_HOME/oauth-secret" ] && SAVED_SECRET="$(cat "$TS_HOME/oauth-secret")"

# 0. clean up any earlier install, so a re-run is a full re-install -------------
if [ -e "$TS_HOME/autostart.sh" ] || pgrep -x tailscaled >/dev/null 2>&1 || [ -e /tmp/grok-tailscale ] || [ -e /tmp/exitnode-watchdog.pid ]; then
  echo "== Existing install found; removing it first"
  pkill -f "$TS_HOME/autostart.sh" 2>/dev/null || true          # a launch in progress
  pkill -f "$TS_HOME/runner.sh" 2>/dev/null || true
  for p in /tmp/grok-tailscale/watchdog.pid /tmp/exitnode-watchdog.pid; do
    [ -s "$p" ] && kill "$(cat "$p")" 2>/dev/null || true       # watchdogs, current and older layout
  done
  if command -v tailscale >/dev/null 2>&1; then
    sudo tailscale set --exit-node= 2>/dev/null || true
    sudo tailscale logout 2>/dev/null || true                     # ephemeral node is removed from the tailnet now
  fi
  sudo pkill -x tailscaled 2>/dev/null || true
  rm -rf /tmp/grok-tailscale /tmp/exitnode-watchdog.pid /tmp/exitnode-watchdog.log
  rm -f "$TS_HOME/runner.sh" "$TS_HOME/oauth-secret" "$TS_HOME/config" "$TS_HOME/autostart.sh" "$TS_HOME/version"
  for f in "$HOME/.profile" "$HOME/.bashrc" "$HOME/.bash_profile" "$HOME/.zshrc"; do
    [ -f "$f" ] && sed -i "/$MARK/d" "$f"
  done
  command -v crontab >/dev/null 2>&1 && { crontab -l 2>/dev/null | grep -vF "$MARK" | crontab - 2>/dev/null || true; }
  sleep 1
fi
export TS_REINSTALL=1                                             # runner reinstalls the Tailscale package this time

# 1. secret --------------------------------------------------------------------
# Prefer TAILSCALE_OAUTH_SECRET when set so a Grok Bot (or any non-interactive caller)
# can install without opening /dev/tty. Never echo or log the secret value.
if [ -n "${TAILSCALE_OAUTH_SECRET:-}" ]; then
  secret="$TAILSCALE_OAUTH_SECRET"
  unset SAVED_SECRET
  secret="$(printf '%s' "$secret" | tr -d '[:space:]')"
  case "$secret" in
    tskey-client-*) ;;
    *) echo "ERROR: TAILSCALE_OAUTH_SECRET must start with tskey-client-" >&2; exit 1 ;;
  esac
else
  secret="${TS_OAUTH_SECRET:-}"
  if [ -z "$secret" ]; then
    if [ -n "$SAVED_SECRET" ]; then
      read -rsp "Tailscale OAuth client secret (tskey-client-...), or press Enter to keep the saved one: " secret </dev/tty
      echo
      if [ -z "$secret" ]; then secret="$SAVED_SECRET"; echo "== Keeping the saved secret"; fi
    else
      read -rsp "Tailscale OAuth client secret (tskey-client-...): " secret </dev/tty
      echo
    fi
  fi
  unset SAVED_SECRET
  secret="$(printf '%s' "$secret" | tr -d '[:space:]')"
  case "$secret" in tskey-client-*) ;; *) echo "ERROR: not a tskey-client- secret" >&2; exit 1 ;; esac
fi
(umask 077; printf '%s' "$secret" >"$TS_HOME/oauth-secret")
chmod 600 "$TS_HOME/oauth-secret"
unset secret TS_OAUTH_SECRET TAILSCALE_OAUTH_SECRET
echo "== Secret saved to $TS_HOME/oauth-secret (mode 600)"

# 2. config + auto-launch script ------------------------------------------------
{
  printf 'RUNNER_URL=%q\n' "$RUNNER_URL"
  for v in EXIT_NODE BACKUP_NODES TAG PORT INTERVAL; do
    [ -n "${!v:-}" ] && printf 'export %s=%q\n' "$v" "${!v}"
  done
} >"$TS_HOME/config"
chmod 600 "$TS_HOME/config"

cat >"$TS_HOME/autostart.sh" <<'AUTOSTART'
#!/usr/bin/env bash
# autostart.sh — written by setup.sh. Heals the connection with the cached grok-tailscale.sh first,
# then loads the latest grok-tailscale.sh from git and re-runs it only if it changed.
# Safe to run any number of times: one instance at a time, and the runner exits fast when all is healthy.
set -uo pipefail
TS_HOME="$HOME/.tailscale"
RUN=/tmp/grok-tailscale
LOG="$TS_HOME/autostart.log"
mkdir -p "$RUN"
log() { echo "$(date '+%F %T') $*" >>"$LOG"; }

exec 9>"$RUN/autostart.lock"
flock -n 9 || exit 0                                   # another launch is already running

. "$TS_HOME/config"
[ -s "$TS_HOME/oauth-secret" ] || { log "ERROR no secret; re-run setup.sh"; exit 1; }

# Secret goes to the runner through its environment only, never on a command line or in logs.
run_runner() {
  TS_OAUTH_SECRET="$(cat "$TS_HOME/oauth-secret")" bash "$TS_HOME/runner.sh" >>"$LOG" 2>&1 9>&-
  log "runner exited with status $?"
}

# Heal first: if a cached runner exists, run it before any network fetch, so a dead exit node is
# fixed right away instead of hanging on curl.
had_cache=0
if [ -s "$TS_HOME/runner.sh" ]; then
  had_cache=1
  run_runner
fi

# If DNS is broken (Grok's resolver is unreachable through the exit node, or Tailscale DNS is down), use public DNS.
runner_host="${RUNNER_URL#*://}"; runner_host="${runner_host%%/*}"; runner_host="${runner_host%%:*}"
getent hosts "$runner_host" >/dev/null 2>&1 || { printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' | sudo tee /etc/resolv.conf >/dev/null; log "DNS was broken; switched to public DNS"; }

# Load the latest runner from git; keep the cached copy if git is unreachable or the download is bad.
tmp="$(mktemp)"
changed=0
if curl -fsSL --max-time 20 "$RUNNER_URL" -o "$tmp" && grep -q '^# grok-tailscale runner' "$tmp" && bash -n "$tmp" 2>/dev/null; then
  if ! cmp -s "$tmp" "$TS_HOME/runner.sh" 2>/dev/null; then
    mv "$tmp" "$TS_HOME/runner.sh"
    changed=1
    log "runner updated from $RUNNER_URL"
  fi
else
  log "WARN could not load runner from git; using cached copy"
fi
rm -f "$tmp"
[ -s "$TS_HOME/runner.sh" ] || { log "ERROR no runner available"; exit 1; }

# Fresh install: run the downloaded runner. Existing install: re-run only if the runner changed.
if [ "$had_cache" -eq 0 ] || [ "$changed" -eq 1 ]; then
  run_runner
fi
AUTOSTART
chmod 700 "$TS_HOME/autostart.sh"
echo "== Wrote $TS_HOME/autostart.sh"

# 3. shell hooks (top of file, so they run before any 'not interactive' early return)
line="[ -x \"\$HOME/.tailscale/autostart.sh\" ] && (\"\$HOME/.tailscale/autostart.sh\" >/dev/null 2>&1 &) $MARK"
for f in "$HOME/.profile" "$HOME/.bashrc" "$HOME/.bash_profile" "$HOME/.zshrc"; do
  case "$f" in *.bash_profile|*.zshrc) [ -f "$f" ] || continue ;; esac
  touch "$f"
  grep -qF "$MARK" "$f" && continue
  { echo "$line"; cat "$f"; } >"$f.tmp" && mv "$f.tmp" "$f"
  echo "== Hooked $f"
done

# 3b. cron: re-check every 5 minutes and at boot, even when no shell is opened (if cron exists)
if command -v crontab >/dev/null 2>&1; then
  { crontab -l 2>/dev/null | grep -vF "$MARK"
    echo "@reboot \$HOME/.tailscale/autostart.sh >/dev/null 2>&1 $MARK"
    echo "*/5 * * * * \$HOME/.tailscale/autostart.sh >/dev/null 2>&1 $MARK"
  } | crontab - && echo "== Added cron entries (every 5 min + @reboot)"
  pgrep -x cron >/dev/null || pgrep -x crond >/dev/null || echo "   note: no cron daemon running; shell hooks still apply"
else
  echo "== No crontab on this computer; relying on shell hooks"
fi

# 4. first launch, in the foreground so you see the result --------------------
echo "== Launching (log: $TS_HOME/autostart.log)"
"$TS_HOME/autostart.sh"
tail -15 "$TS_HOME/autostart.log"

# 5. record the installed version only after a successful launch --------------
printf '%s\n' "$VERSION" >"$TS_HOME/version"
echo "== Installed version $VERSION ($TS_HOME/version)"
echo "== Setup complete. After a rebuild, autostart.sh runs when a shell starts; to run it by hand:"
echo "   ~/.tailscale/autostart.sh"

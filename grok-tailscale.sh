#!/usr/bin/env bash
# version: 1
# grok-tailscale runner — loaded and run by ~/.tailscale/autostart.sh (see setup.sh).
# Joins the tailnet as an ephemeral tagged node, routes all traffic through EXIT_NODE,
# and starts a watchdog that fails over to BACKUP_NODES in order and fails back.
# Safe to run repeatedly: exits quickly when the daemon, login and watchdog are all healthy.
# Manual use: TS_OAUTH_SECRET=tskey-client-... bash grok-tailscale.sh   (or it prompts on a terminal)
main() {
set -euo pipefail
EXIT_NODE="${EXIT_NODE:-irvine-office-synology}"
BACKUP_NODES="${BACKUP_NODES:-sunrise-vm oregon-aws}"
TAG="${TAG:-tag:grok}"
PORT="${PORT:-1055}"
RUN=/tmp/grok-tailscale
mkdir -p "$RUN"

backend() { sudo tailscale status --json 2>/dev/null | grep -o '"BackendState": *"[A-Za-z]*"' | head -1 | grep -o '[A-Za-z]*"$' | tr -d '"'; }
alive() { [ -s "$1" ] && [ -d "/proc/$(cat "$1")" ]; }
# DNS: public resolvers (reachable through the exit node and directly), Grok's own resolver last as a fallback.
# Tailscale DNS is off, so DNS keeps working even when the node is down.
setdns() {
sudo tailscale set --accept-dns=false --netfilter-mode=off 2>/dev/null || true   # netfilter off: Grok kernel lacks connmark; avoids the health-check warning
local f="$HOME/.tailscale/grok-dns" ns
ns=$(awk '/^nameserver/{print $2; exit}' /etc/resolv.conf 2>/dev/null)
case "$ns" in ""|1.1.1.1|8.8.8.8|100.100.100.100) ;; *) [ -s "$f" ] || echo "$ns" > "$f";; esac
{ echo "nameserver 1.1.1.1"; echo "nameserver 8.8.8.8"; [ -s "$f" ] && echo "nameserver $(cat "$f")"; echo "options timeout:2 attempts:2"; } > "$RUN/resolv.conf"
cmp -s "$RUN/resolv.conf" /etc/resolv.conf || sudo cp "$RUN/resolv.conf" /etc/resolv.conf
}
online() { local o; o=$(sudo tailscale status --self=true --peers=false 2>&1) && ! grep -qi offline <<<"$o"; }
healthy() { [ "$(backend)" = Running ] && { online || { sleep 5; online; }; }; }
# Real internet egress (not just Tailscale state): succeeds only if traffic actually reaches the internet.
net_ok() { curl -fsS --max-time 6 $PROXY https://ifconfig.me >/dev/null 2>&1 || curl -fsS --max-time 6 $PROXY https://1.1.1.1/cdn-cgi/trace >/dev/null 2>&1; }
PROXY=""
[ -f "$RUN/mode" ] && [ "$(cat "$RUN/mode")" = userspace ] && PROXY="-x socks5h://localhost:$PORT"
daemon_up() {
for _ in $(seq 1 15); do sudo tailscale status --json >/dev/null 2>&1 && return 0; sleep 1; done
return 1
}

# Fast path: everything already healthy (this runs on every shell start). Skipped on a re-install.
if [ "${TS_REINSTALL:-0}" != 1 ] && command -v tailscale >/dev/null 2>&1 && pgrep -x tailscaled >/dev/null \
   && healthy && net_ok && alive "$RUN/watchdog.pid"; then
setdns
echo "== Already connected; watchdog running"
exit 0
fi

if [ "${TS_REINSTALL:-0}" = 1 ] || ! command -v tailscale >/dev/null 2>&1; then
echo "== Installing Tailscale"
curl -fsSL https://tailscale.com/install.sh | sh
fi
start_daemon() {
sudo pkill -x tailscaled 2>/dev/null || true
sleep 1
if [ "$1" = tun ]; then
sudo nohup tailscaled --state=mem: </dev/null >"$RUN/tailscaled.log" 2>&1 &
else
sudo nohup tailscaled --state=mem: --tun=userspace-networking --socks5-server=localhost:$PORT --outbound-http-proxy-listen=localhost:$PORT </dev/null >"$RUN/tailscaled.log" 2>&1 &
fi
daemon_up
}
MODE=tun
if pgrep -x tailscaled >/dev/null && daemon_up; then
echo "== tailscaled already running"
pgrep -af tailscaled | grep -q userspace-networking && MODE=userspace
else
if [ ! -c /dev/net/tun ]; then
sudo mkdir -p /dev/net
sudo mknod /dev/net/tun c 10 200 2>/dev/null && sudo chmod 666 /dev/net/tun || true
fi
if [ -c /dev/net/tun ] && start_daemon tun; then
echo "== tailscaled started (kernel TUN mode)"
else
MODE=userspace
if ! start_daemon userspace; then
echo "ERROR: tailscaled will not start; last log lines:" >&2
tail -20 "$RUN/tailscaled.log" >&2
exit 1
fi
echo "== tailscaled started (userspace mode, proxy on localhost:$PORT)"
fi
fi
echo "$MODE" >"$RUN/mode"

if ! healthy || ! net_ok; then
if [ -z "${TS_OAUTH_SECRET:-}" ]; then
if [ -t 0 ] || [ -t 1 ]; then
read -rsp "Tailscale OAuth client secret (tskey-client-...): " TS_OAUTH_SECRET </dev/tty
echo
else
echo "ERROR: not logged in and no TS_OAUTH_SECRET; run ~/.tailscale/autostart.sh or setup.sh" >&2
exit 1
fi
fi
case "$TS_OAUTH_SECRET" in tskey-client-*) ;; *) echo "ERROR: not a tskey-client- secret" >&2; exit 1;; esac
echo "== Joining tailnet as $TAG via exit node $EXIT_NODE"
sudo tailscale set --exit-node= 2>/dev/null || true   # drop a dead exit node so the re-auth itself can reach Tailscale
sudo tailscale up --reset --force-reauth --timeout=60s --accept-dns=false --auth-key="${TS_OAUTH_SECRET}?ephemeral=true&preauthorized=true" --advertise-tags="$TAG" --hostname="grok-$(hostname)"
fi
unset TS_OAUTH_SECRET TS_REINSTALL   # keep both out of the watchdog's environment
setdns

echo "== Waiting for exit nodes to appear"
for _ in $(seq 1 30); do sudo tailscale exit-node list 2>/dev/null | grep -q "$EXIT_NODE" && break; sleep 1; done
if ! sudo tailscale set --exit-node="$EXIT_NODE" --exit-node-allow-lan-access=false; then
for b in $BACKUP_NODES; do sudo tailscale set --exit-node="$b" --exit-node-allow-lan-access=false && { echo "== Primary unavailable, using backup $b"; break; }; done
fi
[ "$MODE" = userspace ] && PROXY="-x socks5h://localhost:$PORT"
if alive "$RUN/watchdog.pid"; then kill "$(cat "$RUN/watchdog.pid")" 2>/dev/null || true; fi
EXIT_NODES="$EXIT_NODE $BACKUP_NODES" PROXY="$PROXY" RUN="$RUN" INTERVAL="${INTERVAL:-30}" \
  setsid nohup bash -c "$(declare -f watchdog); watchdog" </dev/null >/dev/null 2>&1 9>&- &
echo $! > "$RUN/watchdog.pid"
echo "== Exit-node watchdog started (order: $EXIT_NODE -> $BACKUP_NODES), log: $RUN/exitnode-watchdog.log"
sleep 2
sudo tailscale status | head -5 || true
echo "== Public IP via exit node:"
curl -s --max-time 10 $PROXY https://ifconfig.me || echo "(no response)"
echo
if [ "$MODE" = userspace ]; then
echo "== Userspace mode: only proxy-aware traffic uses the exit node. For the bot's shell run:"
echo "   export ALL_PROXY=socks5h://localhost:$PORT HTTPS_PROXY=http://localhost:$PORT HTTP_PROXY=http://localhost:$PORT"
fi
}
watchdog() {
local nodes=($EXIT_NODES) cur=0 fails=0 good=0 need=4 i off=0
log() { echo "$(date '+%F %T') $*" >> "$RUN/exitnode-watchdog.log"; }
check() { curl -fsS --max-time 6 -o /dev/null $PROXY https://ifconfig.me 2>/dev/null; }
reach() { sudo tailscale ping -c 1 --timeout 3s "$1" >/dev/null 2>&1; }
setx() { sudo tailscale set --exit-node="$1" --exit-node-allow-lan-access=false; }
log "watchdog started, order: ${nodes[*]}"
while true; do
sleep "$INTERVAL"
# Daemon died or logged out (state is in memory): hand back to autostart.sh, which re-joins with the saved secret.
if ! sudo tailscale status --json >/dev/null 2>&1 || ! sudo tailscale status --json 2>/dev/null | grep -q '"BackendState": *"Running"'; then
log "tailscaled down or logged out; relaunching autostart.sh"
rm -f "$RUN/watchdog.pid"
[ -x "$HOME/.tailscale/autostart.sh" ] && setsid nohup "$HOME/.tailscale/autostart.sh" </dev/null >/dev/null 2>&1 &
exit 0
fi
if sudo tailscale status --self=true --peers=false 2>/dev/null | grep -qi offline; then off=$((off+1)); log "node offline ($off/2)"; else off=0; fi
if [ "$off" -ge 2 ]; then
log "node offline (expired or removed); relaunching autostart.sh to re-join"
rm -f "$RUN/watchdog.pid"
[ -x "$HOME/.tailscale/autostart.sh" ] && setsid nohup "$HOME/.tailscale/autostart.sh" </dev/null >/dev/null 2>&1 &
exit 0
fi
if check; then fails=0; else fails=$((fails+1)); log "check failed via ${nodes[$cur]} ($fails/3)"; fi
if [ "$fails" -ge 3 ]; then
for i in "${!nodes[@]}"; do
[ "$i" -eq "$cur" ] && continue
if reach "${nodes[$i]}" && setx "${nodes[$i]}"; then
log "SWITCH ${nodes[$cur]} -> ${nodes[$i]}"
cur=$i; fails=0; good=0
break
fi
done
fi
if [ "$cur" -ne 0 ]; then
if reach "${nodes[0]}"; then good=$((good+1)); else good=0; fi
if [ "$good" -ge "$need" ] && setx "${nodes[0]}"; then
log "FAILBACK ${nodes[$cur]} -> ${nodes[0]} (after $need good pings)"
cur=0; fails=0; good=0
[ "$need" -lt 64 ] && need=$((need*2))
fi
else
[ "$fails" -eq 0 ] && good=$((good+1))
[ "$good" -ge 120 ] && { need=4; good=0; }
fi
# No egress and none of the exit nodes answer: relaunch autostart.sh now instead of waiting on a dead path.
if [ "$fails" -ge 3 ]; then
any=0
for i in "${!nodes[@]}"; do reach "${nodes[$i]}" && any=1; done
if [ "$any" -eq 0 ] && ! check; then
log "all exit nodes unreachable; relaunching autostart.sh"
rm -f "$RUN/watchdog.pid"
[ -x "$HOME/.tailscale/autostart.sh" ] && setsid nohup "$HOME/.tailscale/autostart.sh" </dev/null >/dev/null 2>&1 &
exit 0
fi
fi
done
}
main "$@"

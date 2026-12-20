#!/bin/bash
# xssh: one-click SSH with public forwarding, no pre-registered frp line needed.
# Starts a private sshd on 127.0.0.1:6666 (pubkey only, fleet key below),
# tunnels it via pinggy (resident auto-reconnect loop, address reported to
# aggregator tj16 ssh-addrs/<hostname>.txt) + cloudflared quick tunnel.
# Usage: curl -fsSL https://raw.githubusercontent.com/p20796911-droid/a3t/main/xssh.sh | bash
set -u
DIR="$HOME/xssh"; mkdir -p "$DIR" "$HOME/.ssh"; chmod 700 "$HOME/.ssh"
FLEET_PUB='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBGxUSpS9jbKj42dgyWJfjID/BZ271uhnQsqG+cvNy6v hatch'
grep -qF "$FLEET_PUB" "$HOME/.ssh/authorized_keys" 2>/dev/null || echo "$FLEET_PUB" >> "$HOME/.ssh/authorized_keys"
chmod 600 "$HOME/.ssh/authorized_keys"
# sshd binary
SSHD="$(command -v sshd || true)"; [ -x /usr/sbin/sshd ] && SSHD=/usr/sbin/sshd
if [ -z "$SSHD" ]; then
  echo "[xssh] installing openssh-server..."
  sudo apt-get update -qq && sudo apt-get install -y -qq openssh-server
  SSHD=/usr/sbin/sshd
fi
# host key + config (private instance, does not touch system sshd)
[ -f "$DIR/host_ed25519" ] || ssh-keygen -t ed25519 -N '' -f "$DIR/host_ed25519" -q
mkdir -p /run/sshd 2>/dev/null || sudo mkdir -p /run/sshd
cat > "$DIR/sshd_config" <<EOF
Port 6666
ListenAddress 127.0.0.1
HostKey $DIR/host_ed25519
PidFile $DIR/sshd.pid
AuthorizedKeysFile $HOME/.ssh/authorized_keys
PasswordAuthentication no
PubkeyAuthentication yes
StrictModes no
UsePAM no
EOF
[ -f "$DIR/sshd.pid" ] && kill "$(cat "$DIR/sshd.pid")" 2>/dev/null; sleep 1
"$SSHD" -f "$DIR/sshd_config" || { echo "[xssh] sshd failed to start"; exit 1; }
echo "[xssh] sshd up on 127.0.0.1:6666"
# public relay via pinggy, resident loop: auto-reconnect (free tunnels expire
# ~60min), report current address to aggregator tj16 so it can always be found
cat > "$DIR/relay_loop.sh" <<'EOS'
#!/bin/bash
DIR="$HOME/xssh"
report() {
  [ -f "$HOME/.ssh/xxh_cpu" ] || return 0
  printf '%s %s %s\n' "$(date '+%F %T')" "$(hostname)" "$1" > "$DIR/addr.txt"
  scp -q -i "$HOME/.ssh/xxh_cpu" -P 15006 -o StrictHostKeyChecking=no -o ConnectTimeout=15 \
    "$DIR/addr.txt" developer@vip.gz.frp.one:/mnt/workspace/xxh-sp/ssh-addrs/$(hostname).txt 2>/dev/null
}
while true; do
  : > "$DIR/relay.log"
  ssh -p 443 -R0:localhost:6666 -o StrictHostKeyChecking=no -o ServerAliveInterval=30 \
      -o ExitOnForwardFailure=yes tcp@a.pinggy.io >> "$DIR/relay.log" 2>&1 &
  RPID=$!
  ADDR=""
  for i in $(seq 1 40); do
    sleep 1
    ADDR="$(grep -oE 'tcp://[A-Za-z0-9.-]+:[0-9]+' "$DIR/relay.log" | tail -1 | sed 's|tcp://||')"
    [ -n "$ADDR" ] && break
    kill -0 $RPID 2>/dev/null || break
  done
  if [ -n "$ADDR" ]; then
    echo "$ADDR" > "$DIR/current_addr"
    report "ssh -p ${ADDR##*:} $(whoami)@${ADDR%:*}"
    # re-report every 10min while alive (timestamp freshness), exit when relay dies
    while kill -0 $RPID 2>/dev/null; do sleep 600; report "ssh -p ${ADDR##*:} $(whoami)@${ADDR%:*}"; done
  fi
  wait $RPID 2>/dev/null
  sleep 5
done
EOS
chmod +x "$DIR/relay_loop.sh"
pkill -f relay_loop.sh 2>/dev/null; pkill -f "a.pinggy.io" 2>/dev/null; pkill -f "serveo.net" 2>/dev/null; sleep 1
rm -f "$DIR/current_addr"
nohup "$DIR/relay_loop.sh" > "$DIR/relay_loop.log" 2>&1 &
echo "[xssh] pinggy relay loop pid $!, waiting for public address..."
ADDR=""
for i in $(seq 1 45); do
  sleep 1
  [ -f "$DIR/current_addr" ] && ADDR="$(cat "$DIR/current_addr")"
  [ -n "$ADDR" ] && break
done
if [ -z "$ADDR" ]; then echo "[xssh] relay not ready yet, loop keeps retrying; log:"; cat "$DIR/relay.log"; exit 1; fi
HOST="${ADDR%:*}"; PORT="${ADDR##*:}"
echo "=================================================="
echo "[xssh] SSH ready (auto-reconnects; latest addr reported to tj16 ssh-addrs/):"
echo "  ssh -p $PORT $(whoami)@$HOST"
echo "=================================================="

# persistent public SSH via cloudflared quick tunnel (no signup, no 60min cap)
ARCH="$(uname -m)"; case "$ARCH" in aarch64) CF=arm64;; x86_64) CF=amd64;; *) CF="";; esac
if [ -n "$CF" ]; then
  [ -x "$DIR/cloudflared" ] || curl -fsSL "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-$CF" -o "$DIR/cloudflared" && chmod +x "$DIR/cloudflared"
  cat > "$DIR/cf_loop.sh" <<EOS
#!/bin/bash
while true; do "$DIR/cloudflared" tunnel --url tcp://localhost:6666 >> "$DIR/cloudflared.log" 2>&1; sleep 5; done
EOS
  chmod +x "$DIR/cf_loop.sh"
  pkill -f cf_loop.sh 2>/dev/null; pkill -f "cloudflared tunnel" 2>/dev/null; sleep 1
  : > "$DIR/cloudflared.log"
  nohup "$DIR/cf_loop.sh" > /dev/null 2>&1 &
  for i in $(seq 1 30); do
    sleep 1
    CFADDR="$(grep -oE '[a-z0-9-]+\.trycloudflare\.com' "$DIR/cloudflared.log" | tail -1)"
    [ -n "$CFADDR" ] && break
  done
  if [ -n "$CFADDR" ]; then
    echo "[xssh] persistent SSH (cloudflared):"
    echo "  ssh -o ProxyCommand='cloudflared access tcp --hostname $CFADDR' $(whoami)@$CFADDR"
  else
    echo "[xssh] cloudflared address not ready, check $DIR/cloudflared.log"
  fi
fi

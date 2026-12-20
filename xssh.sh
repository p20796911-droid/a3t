#!/bin/bash
# xssh: one-click SSH with public forwarding, no pre-registered frp line needed.
# Starts a private sshd on 127.0.0.1:6666 (pubkey only, fleet key below),
# tunnels it via the public bore.pub relay, prints the ssh command.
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
# bore client
ARCH="$(uname -m)"; case "$ARCH" in
  aarch64) BARCH=aarch64-unknown-linux-musl ;;
  x86_64)  BARCH=x86_64-unknown-linux-musl ;;
  *) echo "[xssh] unsupported arch $ARCH"; exit 1 ;;
esac
if [ ! -x "$DIR/bore" ]; then
  echo "[xssh] downloading bore..."
  curl -fsSL "https://github.com/ekzhang/bore/releases/download/v0.6.0/bore-v0.6.0-$BARCH.tar.gz" -o "$DIR/bore.tgz" \
    && tar -xzf "$DIR/bore.tgz" -C "$DIR" && chmod +x "$DIR/bore" \
    || { echo "[xssh] bore download failed (github unreachable from container?)"; exit 1; }
fi
pkill -f "$DIR/bore local" 2>/dev/null; sleep 1
nohup "$DIR/bore" local 6666 --to bore.pub > "$DIR/bore.log" 2>&1 &
echo "[xssh] bore pid $!, waiting for public port..."
PORT=""
for i in $(seq 1 30); do
  sleep 1
  PORT="$(grep -oE 'listening at bore\.pub:[0-9]+' "$DIR/bore.log" | tail -1 | grep -oE '[0-9]+$')"
  [ -n "$PORT" ] && break
done
if [ -z "$PORT" ]; then echo "[xssh] no port assigned, log:"; cat "$DIR/bore.log"; exit 1; fi
echo "=================================================="
echo "[xssh] SSH ready:"
echo "  ssh -p $PORT $(whoami)@bore.pub"
echo "[xssh] bore log: $DIR/bore.log (port changes on restart)"
echo "=================================================="

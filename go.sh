#!/usr/bin/env bash
# a3t: A3 开发环境一键部署 frp 内网穿透 SSH（密码 + 公钥登录）
# 用法: curl -fsSL https://raw.githubusercontent.com/p20796911-droid/a3t/main/go.sh | bash
# frp 配置和密码都在运行时交互输入，不写进本脚本/仓库。
# 可选: bash go.sh '<密码>'  或  A3T_PASS='<密码>' bash go.sh  跳过密码交互。

REPO="p20796911-droid/a3t"
DIR="$HOME/frp-tunnel"
CONF="$DIR/frpc.toml"
FRPC="$DIR/frpc"
FRPC_LOG="$DIR/frpc.log"
FRPC_PID="$DIR/frpc.pid"
SSHD_CONF="$DIR/sshd_config"
SSHD_LOG="$DIR/sshd.log"
SSHD_PID="$DIR/sshd.pid"
# frpc v0.72.0 官方二进制 sha256（本仓库 Release v1 转存）
SHA_AMD64="522352244a4872beaa0ad6fa136c8cc8d2e993e72bcf49f9c8a1d9683770d80e"
SHA_ARM64="b92f35651f25c45a414542d72150474688b6320af03192febcb418e0b4cf2644"

say() { printf '\n==> %s\n' "$*"; }
die() { printf '\n[错误] %s\n' "$*" >&2; exit 1; }

# 从 frp 配置里解析字段（取第一个匹配）
parse_field() { # $1=文件 $2=字段名
  grep -E "^[[:space:]]*$2[[:space:]]*=" "$1" 2>/dev/null | head -n1 \
    | sed -E 's/^[^=]*=[[:space:]]*//; s/[[:space:]]*$//; s/^"//; s/"$//'
}

main() {
  set -u
  local TARGET_USER PASS_IN="${1:-${A3T_PASS:-}}"
  TARGET_USER="$(id -un)"
  [ "$TARGET_USER" = "root" ] && id developer >/dev/null 2>&1 && TARGET_USER="developer"

  # 交互输入统一走 /dev/tty（curl | bash 时 stdin 是管道）
  if [ -z "$PASS_IN" ] || [ ! -s "$CONF" ]; then
    [ -r /dev/tty ] || die "没有可交互的终端，请在 Web IDE 终端里运行本命令"
  fi

  mkdir -p "$DIR" && chmod 700 "$DIR" || die "无法创建 $DIR"

  say "检查 sudo"
  sudo -v </dev/tty || die "sudo 不可用"
  # 后台保活 sudo，避免中途过期
  ( while true; do sudo -n true 2>/dev/null; sleep 50; done ) &
  local SUDO_KEEP=$!
  trap 'kill "$SUDO_KEEP" 2>/dev/null' EXIT

  # ① sshd 本体
  if [ ! -x /usr/sbin/sshd ]; then
    say "未找到 sshd，安装 openssh-server"
    sudo apt-get update </dev/null || die "apt-get update 失败"
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y openssh-server </dev/null \
      || die "安装 openssh-server 失败"
  else
    say "sshd 已存在: $(/usr/sbin/sshd -V 2>&1 | head -n1 || echo /usr/sbin/sshd)"
  fi

  # ② frp 配置：A3T_CFG_URL 指定则直接下载，否则运行时粘贴，不进仓库
  if [ -n "${A3T_CFG_URL:-}" ]; then
    say "从 A3T_CFG_URL 下载 frp 配置"
    curl -fsSL "$A3T_CFG_URL" -o "$CONF" || die "下载配置失败: $A3T_CFG_URL"
    chmod 600 "$CONF"
  fi
  local REUSE=""
  if [ -s "$CONF" ] && [ -z "${A3T_CFG_URL:-}" ]; then
    printf '检测到已有配置 %s。直接回车复用，输入 n 重新粘贴: ' "$CONF"
    read -r REUSE </dev/tty || REUSE=""
  fi
  if [ ! -s "$CONF" ] || [ "$REUSE" = "n" ] || [ "$REUSE" = "N" ]; then
    say "请粘贴 frp 配置全文，粘贴完单独一行输入 EOF 回车结束:"
    local TMP_CONF="$DIR/.frpc.toml.tmp" LINE
    : > "$TMP_CONF" && chmod 600 "$TMP_CONF"
    while IFS= read -r LINE </dev/tty; do
      [ "$LINE" = "EOF" ] && break
      printf '%s\n' "$LINE" >> "$TMP_CONF"
    done
    [ -s "$TMP_CONF" ] || { rm -f "$TMP_CONF"; die "没有收到配置内容"; }
    mv "$TMP_CONF" "$CONF"
  fi
  chmod 600 "$CONF"

  local LOCAL_PORT REMOTE_PORT SERVER_ADDR
  LOCAL_PORT="$(parse_field "$CONF" localPort)"
  REMOTE_PORT="$(parse_field "$CONF" remotePort)"
  SERVER_ADDR="$(parse_field "$CONF" serverAddr)"
  [ -n "$SERVER_ADDR" ] || SERVER_ADDR="vip.gz.frp.one"
  case "$LOCAL_PORT" in ''|*[!0-9]*) die "配置里解析不到 localPort，请检查粘贴内容";; esac
  case "$REMOTE_PORT" in ''|*[!0-9]*) die "配置里解析不到 remotePort，请检查粘贴内容";; esac
  say "配置解析: serverAddr=$SERVER_ADDR localPort=$LOCAL_PORT remotePort=$REMOTE_PORT"

  # ③ 设置登录密码（交互或参数；回车跳过=保留现有密码）
  local PASS1 PASS2 TRY
  if [ -n "$PASS_IN" ]; then
    printf '%s:%s\n' "$TARGET_USER" "$PASS_IN" | sudo chpasswd || die "设置密码失败"
    say "已为 $TARGET_USER 设置密码（来自参数）"
  else
    for TRY in 1 2 3; do
      printf '设置 %s 的 SSH 登录密码（直接回车=保留现有密码）: ' "$TARGET_USER"
      read -rs PASS1 </dev/tty; printf '\n'
      if [ -z "$PASS1" ]; then say "跳过改密码，保留现有密码"; break; fi
      printf '再输一遍确认: '
      read -rs PASS2 </dev/tty; printf '\n'
      if [ "$PASS1" = "$PASS2" ]; then
        printf '%s:%s\n' "$TARGET_USER" "$PASS1" | sudo chpasswd || die "设置密码失败"
        say "已为 $TARGET_USER 设置密码"
        break
      fi
      [ "$TRY" = 3 ] && die "两次密码不一致，已重试 3 次"
      echo "两次不一致，重来"
    done
  fi

  # ④ 独立 sshd 实例：只监听 127.0.0.1:localPort，不碰系统已有 sshd
  say "配置独立 sshd 实例（127.0.0.1:$LOCAL_PORT，密码+公钥登录）"
  sudo mkdir -p /run/sshd
  [ -f "$DIR/ssh_host_ed25519_key" ] || ssh-keygen -q -t ed25519 -N '' -f "$DIR/ssh_host_ed25519_key" </dev/null
  [ -f "$DIR/ssh_host_rsa_key" ] || ssh-keygen -q -t rsa -b 3072 -N '' -f "$DIR/ssh_host_rsa_key" </dev/null
  chmod 600 "$DIR"/ssh_host_*_key
  cat > "$SSHD_CONF" <<EOF
Port $LOCAL_PORT
ListenAddress 127.0.0.1
HostKey $DIR/ssh_host_ed25519_key
HostKey $DIR/ssh_host_rsa_key
PidFile $SSHD_PID
PasswordAuthentication yes
KbdInteractiveAuthentication no
PubkeyAuthentication yes
AuthorizedKeysFile .ssh/authorized_keys
PermitRootLogin prohibit-password
UsePAM no
AllowTcpForwarding yes
X11Forwarding no
Subsystem sftp internal-sftp
EOF

  # 停掉上次的本脚本 sshd（幂等），只认自己的 pidfile
  if [ -f "$SSHD_PID" ]; then
    local OLD; OLD="$(cat "$SSHD_PID" 2>/dev/null || true)"
    if [ -n "$OLD" ] && sudo kill -0 "$OLD" 2>/dev/null; then
      sudo kill "$OLD" 2>/dev/null; sleep 1
    fi
    rm -f "$SSHD_PID"
  fi
  # 端口若被别的进程占着，不硬抢
  if command -v ss >/dev/null 2>&1 && ss -tln 2>/dev/null | grep -qE "[:.]$LOCAL_PORT[[:space:]]"; then
    die "本机端口 $LOCAL_PORT 已被其他进程占用。把 frp 配置里的 localPort 改成一个空闲端口后重跑本命令"
  fi
  sudo /usr/sbin/sshd -t -f "$SSHD_CONF" || die "sshd 配置校验失败"
  sudo /usr/sbin/sshd -f "$SSHD_CONF" -E "$SSHD_LOG" || die "sshd 启动失败，看 $SSHD_LOG"
  sleep 1
  if command -v ss >/dev/null 2>&1; then
    ss -tln 2>/dev/null | grep -qE "127\.0\.0\.1:$LOCAL_PORT[[:space:]]" \
      || die "sshd 没监听 $LOCAL_PORT，看 $SSHD_LOG"
  fi
  say "sshd 已监听 127.0.0.1:$LOCAL_PORT"

  # ⑤ frpc 二进制（按架构从本仓库 Release 下载，校验 sha256）
  local ARCH ASSET WANT_SHA GOT_SHA
  case "$(uname -m)" in
    x86_64|amd64)   ARCH="amd64"; WANT_SHA="$SHA_AMD64";;
    aarch64|arm64)  ARCH="arm64"; WANT_SHA="$SHA_ARM64";;
    *) die "不支持的架构: $(uname -m)";;
  esac
  ASSET="frpc-$ARCH"
  GOT_SHA=""
  [ -x "$FRPC" ] && GOT_SHA="$(sha256sum "$FRPC" 2>/dev/null | awk '{print $1}')"
  if [ "$GOT_SHA" != "$WANT_SHA" ]; then
    say "下载 frpc v0.72.0 ($ARCH)"
    local URL="https://github.com/$REPO/releases/download/v1/$ASSET"
    if command -v curl >/dev/null 2>&1; then
      curl -fL --progress-bar --retry 3 -o "$FRPC.tmp" "$URL" </dev/null || die "下载 frpc 失败: $URL"
    else
      wget -O "$FRPC.tmp" "$URL" </dev/null || die "下载 frpc 失败: $URL"
    fi
    GOT_SHA="$(sha256sum "$FRPC.tmp" | awk '{print $1}')"
    [ "$GOT_SHA" = "$WANT_SHA" ] || { rm -f "$FRPC.tmp"; die "frpc sha256 校验不通过"; }
    mv "$FRPC.tmp" "$FRPC"; chmod +x "$FRPC"
  else
    say "frpc 已存在且校验通过，跳过下载"
  fi
  "$FRPC" --version </dev/null || die "frpc 无法运行"

  # ⑥ 启动 frpc（幂等：先停 pidfile 里的旧进程，不碰机器上其他 frpc）
  if [ -f "$FRPC_PID" ]; then
    local OLD2; OLD2="$(cat "$FRPC_PID" 2>/dev/null || true)"
    if [ -n "$OLD2" ] && kill -0 "$OLD2" 2>/dev/null \
       && grep -qa "$CONF" "/proc/$OLD2/cmdline" 2>/dev/null; then
      kill "$OLD2" 2>/dev/null; sleep 1
      kill -0 "$OLD2" 2>/dev/null && kill -9 "$OLD2" 2>/dev/null
    fi
    rm -f "$FRPC_PID"
  fi
  say "启动 frpc，日志 $FRPC_LOG"
  nohup "$FRPC" -c "$CONF" > "$FRPC_LOG" 2>&1 < /dev/null &
  echo $! > "$FRPC_PID"

  local I OK=""
  for I in $(seq 1 15); do
    sleep 1
    if grep -q "start proxy success" "$FRPC_LOG" 2>/dev/null; then OK=1; break; fi
    kill -0 "$(cat "$FRPC_PID")" 2>/dev/null || break
  done
  if [ -z "$OK" ]; then
    echo "---- frpc 日志最后 20 行 ----"; tail -n 20 "$FRPC_LOG" 2>/dev/null
    die "frpc 未成功建立代理（日志里没有 start proxy success），检查配置后重跑本命令"
  fi

  # ⑦ 连接命令
  say "部署成功 ✅ 在自己电脑上连接:"
  printf '\n    ssh -p %s %s@%s\n\n' "$REMOTE_PORT" "$TARGET_USER" "$SERVER_ADDR"
  echo "说明: 密码就是刚设置的那个；也可用公钥（把公钥加到 ~/.ssh/authorized_keys）。"
  echo "重跑本命令可修复/重启隧道（已有配置回车复用）；日志: $FRPC_LOG / $SSHD_LOG"
}

# A3T_LIB=1 时只加载函数（自测用），正常运行执行 main
[ -n "${A3T_LIB:-}" ] || main "$@"

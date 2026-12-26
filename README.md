# a3t — A3 开发环境一键 frp 内网穿透 SSH

在 A3 开发环境的 Web IDE 终端里粘贴运行一行命令：

```bash
curl -fsSL https://raw.githubusercontent.com/p20796911-droid/a3t/main/go.sh | bash
```

## 流程

1. 脚本检查/安装 `openssh-server`；
2. 提示**粘贴 frp 配置全文**，粘贴完单独一行输入 `EOF` 回车结束（配置只存在本机 `~/frp-tunnel/frpc.toml`，权限 600，不上传任何地方）；
3. 交互设置当前用户（developer）的 SSH 登录密码（输两遍确认；直接回车 = 保留现有密码）；
4. 起一个独立 sshd 实例，只监听 `127.0.0.1:<localPort>`，密码 + 公钥登录都开，不影响机器上已有的 sshd；
5. 按架构（x86_64 / aarch64）下载 frpc v0.72.0（本仓库 Release 转存，sha256 校验）；
6. 后台启动 frpc，等日志出现 `start proxy success`；
7. 打印连接命令，形如：

```bash
ssh -p <remotePort> developer@vip.gz.frp.one
```

## 说明

- **幂等**：重复运行会先停掉上次的 frpc/sshd 再起新的；已有配置时回车复用，输入 `n` 重新粘贴。
- **密码**：只在本机用 `chpasswd` 设置，不写进脚本和仓库。也可以免交互传参：下载后 `bash go.sh '<密码>'`。
- **公钥登录**：把你的公钥加到 `~/.ssh/authorized_keys` 即可，密码登录同时保留。
- **端口被占**：若配置里的 `localPort` 已被本机其他进程占用，脚本会报错退出——把 `localPort` 改成空闲端口（frp 服务端只认 `remotePort`，`localPort` 可任意改）后重跑。
- 文件都在 `~/frp-tunnel/`：`frpc.toml`（配置）、`frpc.log`、`sshd.log`、host key、pidfile。
- frpc 二进制为官方 frp v0.72.0，Release 里附 sha256 校验值，脚本下载后自动校验。

## fssh (encrypted, registered frp tunnel pool)
`fssh.sh.enc` is the AES-256 encrypted one-command SSH deploy script:
auto-picks a free registered frp tunnel, starts private sshd
127.0.0.1:6666 (fleet pubkey) + resident frpc, fixed ssh address.
Decrypt-and-run (passphrase held by owner, not in this repo):
`curl -fsSL https://raw.githubusercontent.com/p20796911-droid/a3t/main/fssh.sh.enc | openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass pass:'<PASSPHRASE>' | bash`

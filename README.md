# Deploy via S3-compatible storage and SSH

组织内部使用的 GitHub Composite Action：把构建产物打包上传到 S3 兼容对象存储，再通过 SSH 让目标服务器下载、解压并执行部署脚本。

```text
GitHub runner                              S3 兼容 OSS                     目标服务器
┌─────────────────────────┐               ┌──────────────┐               ┌────────────────────────────┐
│ deploy-artifacts/       │  tar.zst +    │              │   rclone      │ ~/deploy-artifacts/<UUID>/ │
│   └── 构建产物          │──rclone──────>│  对象存储     │──(SSH 内)────>│   └── 构建产物              │
│                         │   SHA256      │              │               │ 执行 deploy-script/command  │
└─────────────────────────┘               └──────────────┘               └────────────────────────────┘
```

一次调用依次执行：

1. 校验输入，必要时在 runner 上安装 rclone（默认 v1.76.0，SHA256 校验）。
2. SSH 预检目标服务器：`bash`、`tar`、`zstd`、`rclone`、`sha256sum`、`base64`、`mktemp`，并解析/创建远端部署根目录。
3. 把 `./deploy-artifacts` 的内容打成 `tar.zst`（默认 zstd level 3），计算 SHA256，用 rclone 上传。
4. 单次 SSH 会话中，把临时 rclone 配置（600）经 stdin 写到服务器，下载对象、校验 SHA256、解压到 `~/deploy-artifacts/<UUID>`，随后删除临时配置。
5. 单次 SSH 会话中，在解压目录执行传入的脚本文件或多行内联命令，stdout/stderr 实时回显；非零退出码使 job 失败。
6. `if: always()` 清理 runner 上的临时密钥、rclone 配置和本地压缩包。

## 前置要求

### Runner

- 目标 runner：`ubuntu-latest`（Linux），需要 `bash`、GNU tar、`zstd`、`sha256sum`、`ssh`、`unzip`、`curl`。
- runner 未安装 rclone 时，action 会从 `downloads.rclone.org` 下载固定版本；如果 runner 无法访问该域名，请预装 rclone（已安装时不会被替换）。
- runner 需要能访问 S3 兼容 OSS 的 endpoint。

### 目标服务器

- Linux，预装：`bash`、`tar`、`zstd`、`rclone`、`sha256sum`、`base64`、`mktemp`。
- 部署用户拥有可用的 SSH 公钥，且对 `remote-deploy-root`（默认 `~/deploy-artifacts`）有写权限。
- 服务器能访问 OSS endpoint。
- SSH 为非交互会话（`-T`、`BatchMode`）：部署脚本若用 `sudo`，需要免密且不要求 tty。
- OSS 桶必须已存在；action 不会创建桶。
- 生产环境建议传入 `ssh-known-hosts`，避免首次连接 TOFU。

## 快速开始

把 action 发布到组织内仓库后，用 `@v1` 引用：

```yaml
name: deploy
on:
  push:
    branches: [main]

jobs:
  deploy:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7

      - name: Build artifacts
        run: |
          ./build.sh
          mkdir -p deploy-artifacts
          cp -r dist/* deploy-artifacts/

      - name: Deploy
        uses: your-org/deploy@v1
        with:
          # 产物目录（相对 GITHUB_WORKSPACE），默认 ./deploy-artifacts
          artifacts-dir: ./deploy-artifacts

          # S3 兼容 OSS；Aliyun 用 provider=Alibaba，MinIO/Ceph 等按需覆盖
          s3-endpoint: oss-cn-hangzhou.aliyuncs.com
          s3-bucket: my-deploy-bucket
          s3-access-key-id: ${{ secrets.OSS_ACCESS_KEY_ID }}
          s3-secret-access-key: ${{ secrets.OSS_ACCESS_KEY_SECRET }}
          s3-provider: Alibaba
          s3-region: oss-cn-hangzhou

          # 目标服务器
          ssh-host: ${{ secrets.DEPLOY_HOST }}
          ssh-user: deployer
          ssh-private-key: ${{ secrets.DEPLOY_SSH_KEY }}
          ssh-known-hosts: ${{ secrets.DEPLOY_KNOWN_HOSTS }}

          # 部署脚本（相对仓库根目录）
          deploy-script: scripts/deploy.sh
```

`ssh-known-hosts` 可用以下方式生成后存入 secret：

```bash
ssh-keyscan -p 22 your-host > known_hosts
# 非 22 端口会生成 [your-host]:2222 形式的条目
```

### 内联命令模式

`deploy-script` 与 `deploy-command` 二选一：

```yaml
      - name: Deploy
        uses: your-org/deploy@v1
        with:
          s3-endpoint: oss-cn-hangzhou.aliyuncs.com
          s3-bucket: my-deploy-bucket
          s3-access-key-id: ${{ secrets.OSS_ACCESS_KEY_ID }}
          s3-secret-access-key: ${{ secrets.OSS_ACCESS_KEY_SECRET }}
          s3-provider: Alibaba
          s3-region: oss-cn-hangzhou
          ssh-host: ${{ secrets.DEPLOY_HOST }}
          ssh-user: deployer
          ssh-private-key: ${{ secrets.DEPLOY_SSH_KEY }}
          ssh-known-hosts: ${{ secrets.DEPLOY_KNOWN_HOSTS }}
          deploy-command: |
            set -euo pipefail
            rsync -a --delete "$DEPLOY_DIR/" /srv/app/
            sudo systemctl restart my-app
```

## 输入

| 名称 | 必填 | 默认值 | 说明 |
|---|---|---|---|
| `artifacts-dir` | 否 | `./deploy-artifacts` | 要打包的目录，相对 `GITHUB_WORKSPACE` 或绝对路径；只打包内容，隐藏文件也会包含 |
| `compression-level` | 否 | `3` | zstd 压缩等级 1–19；3 是 zstd 默认平衡档 |
| `s3-endpoint` | 是 | — | S3 兼容 endpoint，可带或不带 scheme，如 `https://oss-cn-hangzhou.aliyuncs.com`；不带 scheme 时 rclone 按 `https` 处理 |
| `s3-bucket` | 是 | — | 桶名，必须已存在 |
| `s3-access-key-id` | 是 | — | 建议从 secrets 传入 |
| `s3-secret-access-key` | 是 | — | 建议从 secrets 传入 |
| `s3-region` | 否 | `us-east-1` | 签名 region；Aliyun OSS 例如 `oss-cn-hangzhou` |
| `s3-provider` | 否 | `Other` | rclone provider：`Other`、`Alibaba`、`Minio`、`AWS`、`Cloudflare` 等 |
| `s3-force-path-style` | 否 | 空 | `true`/`false`；空则交给 rclone/provider 默认（Aliyun 会自动用 virtual-host style） |
| `s3-key-prefix` | 否 | `deploy-artifacts` | 对象 key 前缀；实际 key 为 `<prefix>/<owner/repo>/<uuid>.tar.zst` |
| `rclone-extra-config` | 否 | 空 | 追加到 `[deployoss]` 配置段的 `key = value` 行，如 `no_check_bucket = true` |
| `rclone-version` | 否 | `v1.76.0` | runner 缺失 rclone 时安装的版本；必须形如 `v1.76.0` |
| `ssh-host` | 是 | — | 目标服务器主机名或 IP |
| `ssh-port` | 否 | `22` | SSH 端口 |
| `ssh-user` | 是 | — | 部署用户 |
| `ssh-private-key` | 是 | — | SSH 私钥内容，建议从 secrets 传入；支持带 passphrase |
| `ssh-key-passphrase` | 否 | 空 | 私钥 passphrase（非空时通过 ssh-agent 解锁） |
| `ssh-known-hosts` | 否 | 空 | known_hosts 内容；为空时使用 `StrictHostKeyChecking=accept-new` 并告警 |
| `remote-deploy-root` | 否 | `~/deploy-artifacts` | 远端部署根目录；支持 `~`、`~/x`、绝对路径、相对 `$HOME` 的路径 |
| `keep-remote-archive` | 否 | `false` | 解压成功后是否保留服务器上的 `<uuid>.tar.zst` |
| `deploy-script` | 否* | 空 | 仓库内脚本路径（相对 `GITHUB_WORKSPACE`），经 SSH stdin 传输 |
| `deploy-command` | 否* | 空 | 多行内联 bash 脚本，经 SSH stdin 传输 |

\* `deploy-script` 与 `deploy-command` 必须且只能提供一个。

## 输出

| 名称 | 说明 |
|---|---|
| `uuid` | 本次部署 ID，也是远端目录名 |
| `object-key` | 上传到 OSS 的对象 key，可用于审计、回滚、清理 |
| `artifact-sha256` | 产物包 SHA256 |
| `deploy-dir` | 远端解压目录的绝对路径 |

使用示例：

```yaml
      - name: Deploy
        id: deploy
        uses: your-org/deploy@v1
        with:
          # ...
      - run: echo "部署目录：${{ steps.deploy.outputs.deploy-dir }}"
```

## 产物与远端布局

对象 key：

```text
<prefix>/<owner/repo>/<uuid>.tar.zst
# 例：deploy-artifacts/acme/web/6f1c...e2.tar.zst
```

服务器端：

```text
~/deploy-artifacts/
├── <uuid>.tar.zst        # keep-remote-archive=false 时解压成功后删除
└── <uuid>/
    ├── index.html        # 直接是 deploy-artifacts 目录的内容
    ├── assets/
    └── ...
```

打包命令等价于：

```bash
tar -C ./deploy-artifacts -cf - . | zstd -3 -T0 -q -o <uuid>.tar.zst
```

## 部署脚本约定

- 执行方式：远端 `bash -s`（非登录、非交互），cwd 为本次解压目录。
- 可用环境变量：
  - `DEPLOY_DIR`：本次解压目录的绝对路径。
  - `DEPLOY_UUID`：本次 UUID。
  - `DEPLOY_ROOT`：远端部署根目录（`DEPLOY_DIR` 的父目录）。
- 脚本从 stdin 执行，**不要在脚本中交互式读取 stdin**；需要文件时使用 `DEPLOY_DIR` 下的内容。
- 脚本自身决定是否 `set -euo pipefail`；action 不额外注入。
- stdout/stderr 实时进入 action 日志；非零退出码使 action/job 失败。部署脚本输出不会作为 action output 返回。
- 远端解压目录在失败时保留，便于排查；成功后也不会自动删除历史 UUID 目录。

## 安全说明

- **Composite action 不能访问 `secrets` context**：调用方必须像示例一样用 `with:` 把 secret 显式映射为 input。
- action 对 `s3-secret-access-key` 和 `ssh-key-passphrase` 执行日志 mask；私钥内容不会打印。仍建议不要在任何部署脚本里输出密钥。
- 服务器端 rclone 配置是 `mktemp` 创建的 600 临时文件，经 SSH stdin 传输，下载阶段结束即删除；若 SSH 异常断开可能残留，建议使用专用部署用户和独立桶，必要时人工清理 `/tmp/deploy-rclone.*`。
- 上传和下载复用同一套 S3 凭据。请使用独立部署桶、最小权限（PutObject/GetObject），并配置生命周期规则清理历史对象。
- 生产环境请传入 `ssh-known-hosts`；为空时首次连接是 TOFU（accept-new）。
- 只把可信任的构建产物放入 `deploy-artifacts`；tar 解压以部署用户身份执行，符号链接/路径由产物内容决定。
- 部署脚本以非交互 SSH 执行，`sudo` 必须免密且不要求 tty。

## 故障排查

| 现象 | 排查方向 |
|---|---|
| `Required command 'rclone' ...` / 下载失败 | runner 无法访问 `downloads.rclone.org`；预装 rclone 或放通网络 |
| `Missing required command(s) on the target host` | 在服务器安装 rclone/zstd 等；确认 PATH |
| `SSH preflight failed` | host/port/user、私钥、passphrase、known_hosts、防火墙 |
| `Host key verification failed` | `ssh-known-hosts` 与目标主机不匹配（主机重装或更换密钥）；重新 `ssh-keyscan` 并更新 secret |
| `Failed to unlock the SSH private key ...` | passphrase 错误，或 ssh 客户端过旧不支持 `SSH_ASKPASS_REQUIRE`；确认密钥与 passphrase |
| `Remote deploy root is not writable` | `remote-deploy-root` 权限或路径 |
| `NoSuchBucket` / 上传失败 | 桶是否存在、endpoint/region/provider/path-style 是否正确 |
| `NoSuchKey` | `s3-key-prefix` 是否与上传一致；对象是否被生命周期提前删除 |
| `sha256sum: ... FAILED` | 传输损坏或对象被覆盖；重试部署 |
| `Deploy script failed ... (exit N)` | 查看上方脚本输出；远端解压目录已保留 |
| `sudo: a terminal is required` | 配置 NOPASSWD，或在脚本里避免需要 tty 的操作 |

## 清理与运维

远端 UUID 目录会持续累积，建议按保留策略清理（注意避开正在进行的部署）：

```bash
find "$HOME/deploy-artifacts" -mindepth 1 -maxdepth 1 -type d -mtime +7 -exec rm -rf {} +
```

OSS 侧建议给部署桶配置对象过期规则（如 7–30 天），并按需保留 `object-key` 输出用于回滚审计。

## 版本

- 合并后打 `v1` tag，调用方使用 `@v1`；破坏性变更发布 `v2`。
- 仓库自带 `.github/workflows/e2e.yml`：使用 S3Mock（S3 兼容测试服务）和自建 sshd 容器，分别验证 `deploy-script` 与 `deploy-command` 两种模式。

## 本地检查

```bash
bash -n scripts/*.sh test/*.sh test/sshd/*.sh
shellcheck -x scripts/*.sh test/*.sh test/sshd/*.sh
```

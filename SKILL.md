---
name: orca-muse-onboarding
description: >-
  Step-by-step Windows onboarding and remote multi-agent orchestration skill for
  connecting Muse AI to local Orca Desktop/CLI (CodeBuddy, Antigravity, DSH)
  over Tailscale and hardened OpenSSH, with marginal-cost dispatch rules and
  one-command rollback. Use when setting up, verifying, or operating Orca + Muse AI
  remote workflows on Windows.
---

# Orca + Muse AI 多 Agent 远程协同上手指南（Skill）

> 适用系统：Windows 10/11（管理员终端配置 OpenSSH / Tailscale，普通日常使用 Orca Desktop / CLI）。
> 核心原则：**公网零暴露端口、最小权限隔离、合并部署必须人工拍板、按边际现金成本动态派工**。

## 何时使用本 Skill

- 新手从 0 到 1 将本地 Windows 电脑上的 **Orca Desktop + 本地 Agent（CodeBuddy / Antigravity / DSH）** 接入远程 **Muse AI**。
- 需要生成、核对或执行 Tailscale + Windows OpenSSH Server（仅限单个 `/32` IP + 无 BOM UTF-8 公钥）安全配置。
- 需要按边际成本调度多 Agent、隔离 `git worktree` 派工或一键回滚远程入口。

---

## 五步标准执行流程

### 第一步：只读体检（不改电脑）
在安装或修改任何系统配置前，先做只读检查：
1. 检查当前用户（`whoami`）及是否属于管理员组。
2. 检查是否已安装 `Tailscale` 与 `OpenSSH Server`（`sshd` 服务状态）。
3. 检查是否已有放行 22 端口的防火墙规则。
4. 检查专用测试项目目录（如 `C:\Users\<User>\OrcaProjects\test-project`）是否存在且至少有一次初始 Git Commit。

### 第二步：接入 Tailscale 加密私网
1. 使用管理员终端安装（可参考 `scripts/stage-c1-tailscale.ps1`）：
   ```powershell
   winget install --id Tailscale.Tailscale -e --accept-package-agreements --accept-source-agreements
   ```
2. 登录自己的 Tailscale 账号，**保持默认**（不开 subnet routes、exit node、Funnel；保留密钥过期提醒）。
3. 记录本机设备名与 `100.x.x.x` Tailscale IPv4，批准 Muse AI 加入同一 Tailscale 网络并记录其 IPv4。

### 第三步：加固 Windows OpenSSH Server（5 个核心避坑点）
可参考 `scripts/stage-c2-openssh-hardened.ps1`，执行时必须严格遵守：
1. **`Match` 块陷阱**：`AllowUsers`、`PasswordAuthentication no` 等全局参数必须写在 `sshd_config` 第一个 `Match` 行之前，改完运行 `sshd -t` 校验语法。
2. **无 BOM UTF-8**：写入公钥必须使用无 BOM 的 UTF-8（PowerShell 5.1 默认带 BOM 会导致静默失效）。
3. **管理员公钥路径**：管理员账户公钥必须写入 `C:\ProgramData\ssh\administrators_authorized_keys`。
4. **中文系统权限组名**：`icacls` 锁定权限时使用通用 SID（`*S-1-5-32-544` = Administrators，`*S-1-5-18` = SYSTEM）。
5. **防火墙单 IP 锁死**：禁用默认 `OpenSSH-Server-In-TCP`，新建仅允许 Muse AI 单个 `/32` IP 访问 TCP 22 的规则并设为 `-Profile Any` 绑定 Tailscale 网卡。

完成后打印本机 SSH 主机 Ed25519 指纹（纯文字）发给 Muse AI。

### 第四步：只读连通性测试与首次 `worktree` 派工
1. 远程只读验证：`whoami`、`hostname`、`orca status --json`、`orca host list --json`、各 Agent CLI 版本。
2. 在独立 `git worktree` 分支完成首次小任务（如新建 `HELLO.md`），再换另一个 Agent 做只读交叉评审。
3. **人工拍板**：验收报告发给使用者确认后再提交、合并并清理 `worktree`。

### 第五步：日常派工与一键回滚
- **边际成本派工优先级**：
  1. 第一主力：免费额度 Agent（如 `codebuddy`）
  2. 第二主力：包月会员 Agent（如 `antigravity`，保持低频、不无人值守批跑）
  3. 兜底备用：按量扣费 API（如 `dsh`，动用前先提醒扣费，并在 `.gitignore` 忽略 `debug.log`）
- **移出无关项目**：在 Orca 左侧边栏右键 `Home` → `Remove Project from Orca`（不删磁盘文件）。
- **一键回滚**：
  ```powershell
  Stop-Service sshd; Set-Service sshd -StartupType Disabled
  ```
  并删除自定义防火墙规则、清除对应公钥行、在 Tailscale 后台移除远程设备。

---

## 附带资料与脚本

- 小白分步指令教程：`references/20261221-新手小白上手Orca与MuseAI指令教程.md`
- 底层架构与避坑思路：`references/20261221-Orca与MuseAI多Agent远程协同工作流思路.md`
- 自动化安装/配置脚本：`scripts/install-orca-stack-v3.ps1`、`scripts/stage-c1-tailscale.ps1`、`scripts/stage-c2-openssh-hardened.ps1`

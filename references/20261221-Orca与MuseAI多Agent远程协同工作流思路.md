# Orca + Muse AI + 多 Agent 远程协同工作流思路（Windows 版）

> **文档定位**：底层架构思路 / 进阶参考 / AI 博主个人知识库留档
>
> **适用场景**：用远程可信 AI（**Muse AI**）通过私有网络调度本地 Windows 电脑上的 **Orca CLI**，自动编排 **CodeBuddy（WorkBuddy）**、**Antigravity**、**DSH（DeepSeek）** 完成开发、交叉评审与验收。
>
> **核心原则**：公网零暴露端口、最小权限隔离、合并部署必须人工拍板、按**边际成本**动态调度 Agent。

---

## 一、整体架构与组件分工

```
[远程 AI: Muse AI]
         │
         ▼  (Tailscale 加密私网: 仅放行 Muse AI 单 IP /32)
[本地 Windows OpenSSH Server (Port 22, 仅 Ed25519 公钥登录)]
         │
         ▼  (调用本地运行时 IPC)
[Orca Desktop + Orca CLI]
         │
         ├─► codebuddy (WorkBuddy) : 日常主力（优先消耗免费额度）
         ├─► antigravity           : 攻坚与关键评审（包月会员，低频人工盯盘）
         └─► dsh (DeepSeek API)    : 兜底备用（按量扣余额，会掉 debug.log）
```

### ⚠️ 核心思路：按“边际成本”定义派工优先级

不要按行业直觉认为“某个模型单价便宜就先用它”，真实调度必须看**这一单下去要不要额外掏钱**：

| Agent ID | 计费模式 | 每单边际现金成本 | 调度定位 | 注意事项 |
| :--- | :--- | :--- | :--- | :--- |
| **`codebuddy`** | 免费额度 | **0 元**（用完前） | **第一主力**：常规施工 + 常规评审 | 留意额度是定期刷新还是一次性赠送 |
| **`antigravity`** | 包月会员（额度充足） | **0 元**（沉没成本） | **第二主力**：复杂模块、架构/安全评审 | 保持**低频、不无人值守批跑** |
| **`dsh`** | 充值 API Key | **真实扣余额** | **兜底备用**：额度耗尽或需独立第三视角 | 动用前需提示扣费；启动时会掉落 `debug.log` |

---

## 二、前置环境与阶段 A/B（本地就绪）

在打通远程之前，Windows 本机需要具备：
1. **Orca Desktop**（如 `1.4.315`），将 Orca CLI 加入用户 `PATH` 并验证 `orca status --json`。
2. 基础工具链：`git`、`node`、`npm`、`PowerShell ExecutionPolicy = RemoteSigned`。
3. 本地 Agent CLI 均已登录/配置：`antigravity`、`codebuddy`、`dsh`。
4. 专用测试目录：`C:\Users\1\OrcaProjects\test-project`（**必须至少有一次初始 Git Commit**，否则无法创建隔离 worktree）。

---

## 三、阶段 C：Tailscale + OpenSSH 远程安全打通

### C1：部署 Tailscale 私有网络
1. 管理员 PowerShell 安装：`winget install --id Tailscale.Tailscale -e --accept-package-agreements --accept-source-agreements`
2. 登录自己的 Tailscale 账号。**保持默认**：不开 subnet routes、exit node、Funnel；保留密钥过期（默认 180 天，在日历记下续期提醒）。
3. 远程端（Muse AI）运行 `tailscale up` 发送批准链接，用户在后台批准设备 `muse`。
4. 核对双方 Tailscale IPv4（例如：本机 `100.68.81.124`，Muse AI `100.108.135.56`）。

### C2：Windows OpenSSH Server 加固（5 个核心避坑点）
1. **`Match Group administrators` 陷阱**：Windows 默认 `sshd_config` 底部自带 `Match` 块，所有全局参数（如 `AllowUsers`、`PasswordAuthentication no`）**必须写在第一个 `Match` 行之前**，否则 `sshd -t` 直接报错。
2. **UTF-8 BOM 陷阱**：PowerShell 5.1 默认写入带 BOM 的 UTF-8，会导致 OpenSSH 静默忽略整条公钥，**必须用无 BOM 的 UTF-8 写入**。
3. **管理员账户路径陷阱**：Windows OpenSSH 对 Administrators 组成员会忽略用户目录下的 `.ssh/authorized_keys`，公钥必须放在 `C:\ProgramData\ssh\administrators_authorized_keys`。
4. **中文系统权限组名陷阱**：`icacls` 锁定权限时不要写英文组名，直接用通用 SID（`*S-1-5-32-544` = Administrators，`*S-1-5-18` = SYSTEM）。
5. **防火墙单 IP 与 Profile 陷阱**：规则必须设为 `-Profile Any` 并绑定 Tailscale 网卡；禁用默认的 `OpenSSH-Server-In-TCP`，远程地址**精确锁死到 Muse AI 的单个 `/32` IP**。

### C3：只读连通性测试（全部通过才可派工）
远程端通过 SSH 连入后，依次验证 `whoami`、`hostname`、`orca status --json`、`orca host list --json`、各 CLI 版本号及 `test-project` 状态。

**保持在线条件**：电脑插电（接通电源时从不睡眠）、用户保持登录、Tailscale `Connected`、Orca Desktop 在后台运行。

### C4：首次派工验证（全链路闭环）
1. **注册测试项目**：将 `test-project` 注册进 Orca。
2. **隔离施工**：派 Worker 在独立 git worktree 分支新建 `HELLO.md`，工单明令禁止触碰其他文件。
3. **交叉只读评审**：换另一家 Agent 对该 worktree 做只读评审，核对 `diff` 与 `git status`。
4. **人工拍板与合并**：验收报告发给用户确认后，再提交、合并回 `master` 并清理 worktree。

> **实测发现**：`dsh` 启动时会在工作区生成 260 字节的 `debug.log`（Chromium crashpad 无害日志）。在用到 `dsh` 的项目模板 `.gitignore` 中精确添加 `debug.log` 一行即可。

---

## 四、真实项目日常派工 SOP 与安全边界

1. **移出无用/高危项目**：在 Orca 左侧边栏右键默认自带的 `Home` 项目 → `Remove Project from Orca`（仅取消注册，不删磁盘文件）。
2. **数据与部署隔离**：绝不把含真实用户数据或生产密钥/ `.env` 的目录直接交给 Agent；生产部署和数据库变更必须人工拍板。
3. **按模块打包派工**：Orca 每次派工都有固定工单前言开销，把同一模块的小改动打包成一张工单，能显著节省免费额度并降低调用频率。
4. **统一工单模板要素**：目标、范围、禁区、验收标准。

---

## 五、一键回滚思路（随时可退）
1. 停止并禁用 SSH：`Stop-Service sshd; Set-Service sshd -StartupType Disabled`
2. 删除自定义防火墙规则 `OpenSSH-Tailscale-Only-In-TCP`。
3. 从 `administrators_authorized_keys` 中删除远程端公钥行，恢复原始 `sshd_config` 备份。
4. 在 Tailscale 管理后台禁用/删除 `muse` 设备。
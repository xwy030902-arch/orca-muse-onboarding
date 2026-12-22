# orca-muse-onboarding

新手小白上手 **Orca Desktop/CLI + Muse AI** 多 Agent 远程协同工作流的 Antigravity Skill 与配套脚本包。

## 目录结构

- `SKILL.md`：Skill 主入口，包含 5 步标准执行流程、OpenSSH 加固 5 大避坑点、边际成本派工规则与一键回滚。
- `references/`：
  - `20261221-新手小白上手Orca与MuseAI指令教程.md`：可直接复制发给本地 Agent 与 Muse AI 的小白分步指令与 FAQ。
  - `20261221-Orca与MuseAI多Agent远程协同工作流思路.md`：完整架构图、组件分工与安全边界复盘。
- `scripts/`：
  - `install-orca-stack-v3.ps1`
  - `stage-c1-tailscale.ps1`
  - `stage-c2-openssh-hardened.ps1`

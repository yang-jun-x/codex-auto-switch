# codex-auto-switch

**中文** | [English](#english)

让 [Codex](https://openai.com/codex/) 桌面端在 **cc-switch 切换供应商后，所有历史对话自动无缝接续**——不再"一直重连"，进度一条不丢。

## 解决什么问题

Codex 把 `model` + `model_provider` **钉死在每个会话上**（`~/.codex/state_5.sqlite → threads` 表）。当你用 [cc-switch](https://github.com/farion1231/cc-switch) 在 OpenAI 原生 / 中转站 / 阿里云百炼等平台之间切换时，旧会话仍然请求旧平台的模型：

- 模型在新平台不存在 → `503 No available channel` → 重试 5 次 → 界面**一直重连**
- provider 钉在 `openai` 但本机未登录 → `401` → 同样重连
- Codex **0.180 起**：上下文压缩读的是会话日志里最后一条 `turn_context`，
  只改数据库还会报 `Model not found` / `Failed to run pre-sampling compact`（本方案一并修）

而对话历史其实 100% 存在本地，与平台无关——只要把"钉子"重指到新平台，**上下文、工作目录、附件全部保留，直接接着干**。

## 工作原理

```
cc-switch 里点切换
  └→ 重写 ~/.codex/config.toml
      └→ codex-repoint-watch（守护：1.5s 轮询 + 4s 防抖
                              + 每 10 分钟兜底体检 + 启动时自检）
          └→ 识别 (provider, base_url, model) 三元组变化才触发
              └→ codex-repoint --auto
                  ├─ 闸1：在线拉取新平台 /models，目标模型不存在 → 中止不写库
                  ├─ 闸2：只读算计划；所有会话健康 → 直接退出，不碰桌面端
                  ├─ 关桌面端 → 自动备份 → UPDATE threads → 清理 UI 死模型
                  ├─ 补 rollout：改会话 JSONL 最后一条 turn_context 的 model
                  │  （Codex 0.180 的上下文压缩读这里，只改库不够）
                  └→ 原本在运行才自动重启桌面端
```

- **跨平台**：Linux / Windows 同一套 Python 代码（3.11+，纯标准库，零依赖），`sys.platform` 自动分流
- **新供应商零配置**：监听的是 config.toml 文件本身，任何 OpenAI 兼容平台加入 cc-switch 即自动生效
- **安全**：写库前自动备份；只 UPDATE 从不 DELETE；在线校验防呆；改 rollout 走原子替换 + 旧值留档
- **扛得住 0.180**：同时修数据库与 rollout 里的 `turn_context`，长会话的上下文压缩不会再报
  `Model not found` / `Failed to run pre-sampling compact`

## 快速开始

**Linux**
```bash
bash linux/install.sh        # 一键安装（幂等）
bash linux/uninstall.sh      # 卸载（--purge 连脚本删）
```

**Windows**（需 Python 3.11+）
```powershell
powershell -ExecutionPolicy Bypass -File windows\install.ps1
powershell -ExecutionPolicy Bypass -File windows\uninstall.ps1
```

Windows 的自启用**双保险**：计划任务 `CodexRepointWatch`（每 5 分钟续命 + 挂了自动拉起）
\+ 启动文件夹快捷方式（开机立刻起）。前者不受"设置 → 启动应用"开关影响——
本机就踩过"启动文件夹里的文件还在、但被系统禁用、守护静默停了 6 天"的坑。

装完后在 cc-switch 里正常切换即可，无需任何手动操作。

手动兜底命令：
```bash
codex-repoint --dry-run                      # 预览会话健康度（含待补的 turn_context）
codex-repoint                                # 只修坏的会话
codex-repoint --all                          # 全部统一到当前模型
codex-repoint -p openai -m gpt-6.3-astra     # 额度恢复，切回原生
codex-repoint --no-rollout-patch             # 只改数据库，不动会话 JSONL（排障用）
```

## 文档

| 文档 | 内容 |
|---|---|
| [Codex平台切换自动化文档.md](Codex平台切换自动化文档.md) | 根因分析、三平台兼容矩阵、架构、双平台部署、排障手册、实战记录 |
| [Linux方法清单.md](Linux方法清单.md) | Linux 完整操作清单：安装/验证/日常/排障/回滚 |

## 安全说明

- 脚本只读写 `~/.codex` 下的配置与数据库，从不上传任何数据
- 每次写库前自动备份到 `~/.codex/backups/<时间戳>/`；
  改 rollout 时额外把被替换的旧 `turn_context` 留档为 `rollout-turn-context-orig.jsonl`
- 改 rollout 用「临时文件 + 原子替换」，不会写出半截文件
- 发布前已扫描确认：仓库内无任何 API key 与个人信息

## 许可

[MIT](LICENSE)

---

<a id="english"></a>
# English

Make the [Codex](https://openai.com/codex/) desktop app **seamlessly continue every existing conversation after switching providers via [cc-switch](https://github.com/farion1231/cc-switch)** — no more endless "reconnecting", zero progress lost.

## The Problem

Codex **pins `model` + `model_provider` per conversation** (in `~/.codex/state_5.sqlite → threads`). When you switch between OpenAI native / relay stations / Alibaba Cloud Model Studio via cc-switch, old conversations keep requesting the old platform's model:

- Model doesn't exist on the new platform → `503 No available channel` → 5 retries → **endless "reconnecting"**
- Provider pinned to `openai` while signed out → `401` → same loop

Yet the conversation history is 100% local and platform-agnostic — repoint the pins and **everything (context, working directory, attachments) is preserved**.

## How It Works

A watcher daemon polls `~/.codex/config.toml` (1.5s poll + 4s debounce, plus a
10-minute reconcile sweep and a check at startup). When the effective
`(provider, base_url, model)` triple changes, it runs `codex-repoint --auto`, which:

1. **Gate 1**: validates the target model against the new platform's live `/models` endpoint — aborts without writing if not found
2. **Gate 2**: computes the repair plan read-only — exits silently if all conversations are healthy (never touches the desktop app unnecessarily)
3. Otherwise: closes the app → auto-backs up both DBs → updates pinned models → cleans dead models from the UI recents → rewrites the **last `turn_context`** in each session's rollout JSONL (Codex 0.180 reads the model from there when compacting, so DB-only edits still fail) → restarts the app if it was running

- **Cross-platform**: one Python codebase (3.11+, stdlib only, zero dependencies) for Linux & Windows, branching on `sys.platform`
- **Zero config for new providers**: it watches the file, not cc-switch — any OpenAI-compatible provider works out of the box
- **Safe**: backups before every write; UPDATE-only, never DELETE; rollout edits are atomic (temp file + `os.replace`) with the old value archived

## Quick Start

**Linux**: `bash linux/install.sh` · **Windows**: `windows\install.ps1` (needs Python 3.11+)

On Windows the autostart is doubly redundant: a scheduled task (re-fires every 5 minutes, restarts the daemon if it died) **plus** a Startup-folder shortcut (immediate start at logon). The task is immune to the "Settings → Startup apps" toggle — a real failure mode where the shortcut stayed on disk but Windows had silently disabled it.

Then just switch providers in cc-switch as usual — everything else is automatic.

Manual fallback: `codex-repoint --dry-run` / `codex-repoint` / `codex-repoint --all` / `codex-repoint -p openai -m <model>` / `codex-repoint --no-rollout-patch`

## Docs

Full documentation is in Chinese (see the two `.md` files above).

## License

[MIT](LICENSE)

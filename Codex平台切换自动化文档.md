# Codex 多平台切换自动化 —— 部署与排障文档

> 解决问题：Codex 桌面端"一直重连"、切换供应商后旧对话无法继续（含 0.180 新引入的压缩失败）。
> 适用环境：Linux（本机已部署完毕）+ Windows（按本文第 5 节部署）。
> 最后更新：2027-01-02 · 全部结论均经过实机验证
> 本次新增：**第 12 节 上游 cc-switch bug #10688**（统一会话历史迁移只改 provider 不改 model）

---

## 1. 问题根因（为什么切换平台后旧对话会"一直重连"）

Codex 把 **model + model_provider 钉死在每个会话上**，存储在：

```
~/.codex/state_5.sqlite → threads 表（列：model、model_provider、reasoning_effort）
```

切换供应商（cc-switch）只改 `~/.codex/config.toml`，**不会**碰旧会话的钉子。于是：

| 场景 | 结果 |
|---|---|
| 旧会话钉的模型在新平台不存在 | `503 No available channel` / `model_not_found` → Codex 重试 5 次 → 界面**一直重连** |
| provider 钉在 `openai` 但本机未登录/额度用完 | `401` → 同样重连 |
| **分叉会话**（0.180+ 多智能体 agent thread）钉着旧模型 | `Unknown model X` → 预采样压缩重试 5 次 → `Failed to run pre-sampling compact` → 发消息即报错 |
| 附带问题：桌面端未登录时 Remote Control 每秒重连 | 日志刷屏 `remote control requires ChatGPT authentication` |

**分叉会话盲区（2027-01-02 实战发现）**：Codex 0.180 的多智能体/续写会话会产生
`rollout-<时间>-<父ID>_<子ID>.jsonl` 双 ID 文件。子线程在 `threads` 表**没有行**，
其模型钉子记录在 rollout 文件内最后一条 `turn_context` 里——只改数据库覆盖不到它。
`codex-repoint` 已支持（与上游 12-30 的 rollout 补丁方案统一）：修补**每个**受影响
会话 rollout 里最后一条 `turn_context` 的 model/effort——优先等长改写（行尾补空格，
字节数不变，历史投影游标继续有效），变长时才整文件重写并归零该会话投影游标；
原子写 + 旧值留档，可用 `--no-rollout-patch` 关闭。分叉文件即父会话的 rollout，
随父会话一并覆盖（详见第 11 节）。

**重要事实（实测验证）：**
- 对话历史 100% 存在本地（`~/.codex/sessions/**/*.jsonl` + `thread_history_1.sqlite`），与平台无关。改 threads 表重指模型后，**上下文、工作目录、附件全部保留**，可直接继续干活。
- rollout JSONL 里也写了 `model_provider`，但**数据库优先**，rollout 不会覆盖（实测确认）。
- 换模型重开会话时 Codex 会提示 "recorded with model X"，可用
  `codex features enable suppress_model_change_announcements` 关闭（本机已开）。

### 三平台模型名兼容矩阵（2026-12-20 实测）

| | OpenAI 原生（13 个） | coderapi.vip 中转（19 个） | 阿里云百炼（197 个） |
|---|---|---|---|
| OpenAI 原生 | — | **✔ gpt-\* 名称互为镜像** | ✘ 不互通 |
| coderapi 中转 | **✔ 同上** | — | ✘ 不互通 |
| 阿里百炼 | ✘ | ✘ | — |

- 原生 ↔ 中转站：只换 provider 即可，模型名通用（gpt-5.6-sol/luna/terra、gpt-6-sol/luna/astra、gpt-6.1-sol/terra、gpt-6.2-sol/astra、gpt-6.3-astra…）。
- 百炼是 deepseek-\*/qwen\*/glm-\*/kimi-\*/MiniMax-\* 体系，与 gpt-\* 零交集，provider 和 model 必须一起换。
- 推理档位差异：原生支持 `ultra`，中转/百炼多数不支持；`qwen3.8-flash` 只有 `low/medium/xhigh`。脚本会自动降级到支持的档位。

---

## 2. 解决方案架构

```
cc-switch 里点切换
  └→ 重写 ~/.codex/config.toml
      └→ codex-repoint-watch（守护：1.5s 轮询文件哈希 + 4s 防抖
                              + 每 10 分钟兜底体检 + 启动时自检）
          └→ 识别 (provider, base_url, model) 三元组变化才触发
              └→ codex-repoint --auto
                  ├─ 闸1：在线拉取目标平台 /models，校验目标模型真实存在
                  │       （不存在 → 中止且不写库，列出可用模型）
                  ├─ 闸2：只读算计划；所有会话健康 → 直接退出，绝不碰桌面端
                  ├─ 关桌面端 → 备份两库 → UPDATE threads → 清理 UI「最近使用」死模型
                  ├─ 补 rollout：把每个会话 JSONL 里**最后一条 turn_context** 的
                  │   model/provider 换成新值（0.180 的压缩请求读这里）
                  └→ 原本在运行才自动重启桌面端（带 remote-control 抑制变量）
```

默认策略是**只修坏掉的**：provider 不符或模型已下架的会话才重指；仍可用的会话保留用户原选择。要全部统一用 `--all`。

> 0.180 起多了一道"补 rollout"：只改 `state_5.sqlite` 已经不够，压缩（pre-sampling compact）
> 会从会话 JSONL 的最后一条 `turn_context` 里读模型名。详见第 11 节。

---

## 3. 文件清单

| 文件 | 作用 | Linux 位置（已部署） | Windows 位置（install.ps1 自动放） |
|---|---|---|---|
| `codex-repoint` | 重指脚本（跨平台 Python，需 3.11+） | `~/.local/bin/` | `%USERPROFILE%\.local\bin\` |
| `codex-repoint-watch` | 监听守护（跨平台） | `~/.local/bin/` | `%USERPROFILE%\.local\bin\` |
| `codex-repoint-watch.service` | systemd 用户服务 | `~/.config/systemd/user/` | 不需要（计划任务 + 启动文件夹，双保险） |
| `install.ps1` / `uninstall.ps1` | Windows 一键装/卸 | 不需要 | `windows\` 目录 |
| `codex-repoint.cmd` | Windows 命令包装器 | 不需要 | `%USERPROFILE%\.local\bin\` |
| 计划任务 `CodexRepointWatch` | 每 5 分钟重复触发，守护挂了自动拉起 | 不需要（systemd 已够） | 任务计划程序 |
| 环境变量 `CODEX_INTERNAL_APP_SERVER_REMOTE_CONTROL_DISABLED=1` | 关掉未登录时的每秒重连循环 | desktop 覆盖 + environment.d | install.ps1 设置用户级 |

环境变量覆盖项（两平台通用）：
- `CODEX_HOME`：默认 `~/.codex`
- `CODEX_APP_BIN`：桌面端可执行文件路径（Windows 找不到 ChatGPT.exe 时手动指定；**Store 版带版本号，升级后必失效**）
- `CODEX_APP_AUMID`：桌面端 AUMID（如 `OpenAI.Codex_2p2nqsd0c76g0!App`），**版本无关**，脚本重启桌面端时优先用它
- `CODEX_APP_PROC`：进程匹配名（默认 Linux `ChatGPT` / Windows `ChatGPT.exe`）
- `CODEX_REPOINT_RECONCILE_SEC`：兜底体检间隔，默认 600 秒（设 0 关闭）
- `CODEX_REPOINT_COOLDOWN_SEC`：两次修复之间的冷却，默认 900 秒
- `CODEX_REPOINT_NO_STARTUP`：设为 1 则守护启动时不做自检

运行日志：`~/.codex/repoint-watch.log`
自动备份：`~/.codex/backups/<时间戳>/`（每次写库前备份 state_5.sqlite + .codex-global-state.sqlite；
补了 rollout 时额外留 `rollout-turn-context-orig.jsonl` 记录被改掉的旧 turn_context）

---

## 4. Linux 部署步骤（本机已完成，供其他 Linux 机器复现）

```bash
# 1) 放置脚本
mkdir -p ~/.local/bin
cp codex-repoint codex-repoint-watch ~/.local/bin/
chmod +x ~/.local/bin/codex-repoint ~/.local/bin/codex-repoint-watch

# 2) 抑制 Remote Control 重连循环（桌面入口覆盖）
mkdir -p ~/.local/share/applications
cp /usr/share/applications/chatgpt.desktop ~/.local/share/applications/
sed -i 's|^Exec=chatgpt %U|Exec=env CODEX_INTERNAL_APP_SERVER_REMOTE_CONTROL_DISABLED=1 /usr/bin/chatgpt %U|' \
    ~/.local/share/applications/chatgpt.desktop
mkdir -p ~/.config/environment.d
echo 'CODEX_INTERNAL_APP_SERVER_REMOTE_CONTROL_DISABLED=1' \
    > ~/.config/environment.d/99-codex-remote-control.conf

# 3) 注册守护服务
mkdir -p ~/.config/systemd/user
cat > ~/.config/systemd/user/codex-repoint-watch.service <<'EOF'
[Unit]
Description=Auto repoint Codex threads after cc-switch provider change
After=default.target

[Service]
Type=simple
ExecStart=%h/.local/bin/codex-repoint-watch
Restart=always
RestartSec=3
Environment=PATH=%h/.local/bin:/usr/local/bin:/usr/bin:/bin
Environment=DISPLAY=:0
Environment=DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus

[Install]
WantedBy=default.target
EOF
systemctl --user daemon-reload
systemctl --user enable --now codex-repoint-watch

# 4) 关闭换模型提示（可选）
codex features enable suppress_model_change_announcements

# 5) 验证
tail -f ~/.codex/repoint-watch.log     # 应看到"启动…监听"
codex-repoint --dry-run                # 应列出各会话健康度
```

> 注意：unit 里 `run/user/1000` 的 1000 换成你的 `id -u`。
> 服务随用户登录启动、注销停止（未开 linger），符合桌面场景。

---

## 5. Windows 部署步骤

### 5.1 前置要求
1. **Python 3.11+**：python.org 下载，安装时勾选 *Add python.exe to PATH*
   （脚本用标准库 tomllib/sqlite3，无需 pip 装任何东西）
2. **Codex/ChatGPT 桌面端** 已安装
3. **cc-switch** 已安装（它负责切换，本方案负责善后）

### 5.2 一键安装
把整个 `codex-auto-switch` 文件夹拷到 Windows 机器，然后：

```powershell
cd codex-auto-switch\windows
powershell -ExecutionPolicy Bypass -File install.ps1
```

install.ps1 会依次：检查 Python → 复制脚本到 `%USERPROFILE%\.local\bin` →
加入用户 PATH → 设置 remote-control 抑制环境变量 → 记录桌面端路径与 AUMID →
**注册计划任务 `CodexRepointWatch`（每 5 分钟重复触发）** →
在「启动」文件夹创建 pythonw 无窗口自启（并重新启用被系统禁用过的启动项）→
关掉换模型提示 → 立即启动守护并回显日志。

> 为什么要**两个**自启：Windows 会把启动项记进
> `HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder`，
> 被禁用后就是"文件还在、永不启动"（本机 2026-12-24 起就是这样静默失效的）。
> 计划任务不受那个开关影响；启动文件夹负责开机立刻起，计划任务负责续命兜底。
> 脚本自身有单实例锁，两者同时拉起也只会留下一个守护进程。

> 注册计划任务用「重复触发」而非 `-AtLogOn`：非管理员注册 AtLogOn 触发器会报"拒绝访问"，
> 重复触发不需要提权，代价是开机后最多 5 分钟才拉起（启动文件夹已覆盖这几分钟）。
> 想立刻起：`Start-ScheduledTask -TaskName CodexRepointWatch`。

> 任务计划程序里看到「上次运行结果 = `0x800710E0`」不用管：那是
> `MultipleInstances=IgnoreNew` 的正常回执，意思是"上一实例还在跑，这次触发跳过"，
> 恰好说明守护一直活着。

### 5.3 验证
```powershell
# 守护日志（应看到"启动…监听"）
# 注意 -Encoding UTF8：日志是 UTF-8，PowerShell 5.1 默认按本地代码页读会显示乱码
Get-Content "$env:USERPROFILE\.codex\repoint-watch.log" -Tail 5 -Encoding UTF8

# 手动预览（新开的终端里，PATH 已含 .local\bin）
codex-repoint --dry-run
```
然后在 cc-switch 里随便切一次供应商，10 秒内日志应出现
`检测到供应商切换` → `repoint 完成`。

### 5.4 Windows 与 Linux 的差异对照

| 项 | Linux | Windows |
|---|---|---|
| Codex 数据目录 | `~/.codex/` | `C:\Users\<你>\.codex\`（相同结构） |
| 桌面端进程 | `ChatGPT`（pgrep -f） | `ChatGPT.exe`（tasklist）；不一致时用 `CODEX_APP_PROC` 覆盖 |
| 关/开桌面端 | pkill / setsid | `taskkill /IM ChatGPT.exe /T /F` / DETACHED_PROCESS 启动 |
| 桌面端路径 | `/usr/bin/chatgpt` | 自动从 `Get-AppxPackage` 推导（记 `CODEX_APP_BIN` + 版本无关的 `CODEX_APP_AUMID`） |
| 守护自启 | systemd 用户服务 | 计划任务（每 5 分钟续命）+ 启动文件夹 .lnk（开机即起），双保险 |
| remote-control 抑制 | desktop 覆盖 + environment.d | 用户级环境变量（setx，install.ps1 已做） |
| 文件锁 | fcntl.flock | msvcrt.locking（脚本内自动适配） |

### 5.5 卸载
```powershell
powershell -ExecutionPolicy Bypass -File windows\uninstall.ps1
```

---

## 6. 日常使用

### 全自动（推荐，什么都不用做）
cc-switch 切换 → 等 5~10 秒 → 直接用。旧对话自动重指到新平台，历史完整保留。

行为细则：
- 切换后**仍可用**的会话保留原模型（尊重每会话的模型选择）；
- 桌面端若开着会被自动关闭→修复→重启；**正在生成中的那一轮会丢**（历史已落盘），尽量等回复结束再切；
- 目标模型在新平台不存在时守护会拒绝执行并记录日志，不会把会话改坏。

### 手动命令（自动化的兜底）
```bash
codex-repoint --dry-run                     # 预览：哪些会话坏了、会被指到哪、要补几条 turn_context
codex-repoint                               # 只修坏的（交互确认）
codex-repoint --all                         # 全部会话强制统一到当前模型
codex-repoint -m gpt-6.3-astra              # 指定目标模型
codex-repoint -p openai -m gpt-6.3-astra --restart   # 额度恢复，切回 GPT 原生
codex-repoint --no-validate                 # 离线环境跳过在线校验
codex-repoint --no-rollout-patch            # 只改数据库、不碰会话 JSONL（排障用）
```

切回 OpenAI 原生的前提：先在 cc-switch 切回 Official（恢复 auth.json 登录态），
守护/脚本会自动把钉在第三方的会话重指回 `openai/<模型>`。

---

## 7. 排障手册（本次实战沉淀）

### 7.1 一键体检
```bash
codex doctor --network-only        # 官方诊断：config/websocket/reachability
tail -50 ~/.codex/repoint-watch.log
```

### 7.2 Codex 日志库查询（重连原因都在这）
日志在 `~/.codex/logs_2.sqlite`（表 `logs`，**`ts` 是秒级 epoch，不是毫秒**；
另有 `ts_nanos` 字段）：

```bash
python3 - <<'EOF'
import sqlite3, datetime
c = sqlite3.connect('/home/USERNAME/.codex/logs_2.sqlite')
def t(ts): return datetime.datetime.fromtimestamp(ts).strftime('%H:%M:%S')
# 最近的错误/警告
for ts, lv, tg, b in c.execute(
    "select ts,level,target,feedback_log_body from logs "
    "where level in ('ERROR','WARN') order by ts desc limit 20"):
    print(t(ts), lv, tg.split('::')[-1], str(b)[-200:].replace('\n',' '))
EOF
```

特征速查：
| 日志内容 | 含义 | 处理 |
|---|---|---|
| `503 No available channel for model X` | 会话钉的模型 X 在当前平台不存在 | `codex-repoint` |
| `model_not_found` | 同上 | 同上 |
| `stream disconnected - retrying (n/5)` | 上述错误的重试表现 | 同上 |
| `Model not found: gpt-6.3-astra` / `Failed to run pre-sampling compact` | 0.180 的压缩读 rollout 里最后一条 `turn_context`，库里改了这里没改 | `codex-repoint --auto`（默认会补 rollout，见第 11 节） |
| 日志里连"检测到供应商切换"都没有 | 守护根本没在跑（启动项被系统禁用） | 重跑 `install.ps1`，或 `Start-ScheduledTask -TaskName CodexRepointWatch` |
| `failed to connect to Responses WebSocket` | provider 开了 websocket 但中转站不支持 | 确认 `codex doctor` 显示 `supports websockets false`；老版本用 `-c features.responses_websockets=false` |
| `remote control requires ChatGPT authentication` 每秒刷 | 未登录 + Remote Control 开启 | 环境变量抑制（见第 3 节） |
| cc-switch 日志 `401 认证失败…仍按第三方供应商的配置发出` | 切到官方但旧会话钉着第三方 | `codex-repoint -p openai -m <模型>` |

### 7.3 平台探活 / 余额（curl）
```bash
# 模型列表（中转站在 Cloudflare 后面，UA 必须是 curl 风格，Python-urllib 会 403）
curl -sS https://<base_url>/models -H "Authorization: Bearer <key>" | python3 -m json.tool | grep '"id"'

# coderapi.vip 余额（new-api 系）
curl -sS https://coderapi.vip/v1/dashboard/billing/subscription -H "Authorization: Bearer <key>"
curl -sS https://coderapi.vip/v1/dashboard/billing/usage       -H "Authorization: Bearer <key>"
# hard_limit_usd=剩余美元, total_usage=已用美元, access_until=0 表示不过期

# 端到端最小验证
curl -sS https://<base_url>/responses -H "Authorization: Bearer <key>" \
  -H "Content-Type: application/json" \
  -d '{"model":"<模型>","stream":false,"input":"hi"}'
```

cc-switch 自己的请求流水（含每次 401/503 的模型与错误文本）：
`~/.cc-switch/cc-switch.db → proxy_request_logs 表`。

### 7.4 会话健康度速查
```bash
python3 - <<'EOF'
import sqlite3, collections
c = sqlite3.connect('/home/USERNAME/.codex/state_5.sqlite')
print(collections.Counter(f'{p}/{m}' for p, m in
      c.execute('select model_provider, model from threads')))
EOF
```

### 7.5 已知坑清单
1. **Python-urllib UA 被 Cloudflare 403** → 请求 `/models` 必须伪装 `User-Agent: curl/8.5.0`（脚本已内置，且自动尝试走代理/绕代理两条路径）。
2. **`ultra` 档位仅原生支持** → 切到第三方需降级，切回原生脚本不会误降（分别查 `model_catalog_json` 与 `models_cache.json`）。
3. **UI「最近使用」下拉会残留死模型** → 存在 `.codex-global-state.sqlite → settings` 表 `composer-recent-model-configurations-v1`，脚本自动清理（仅当真有死模型时才动它）。
4. **改库必须先关桌面端**（SQLite 写冲突），脚本自动处理；手动改库时切记。
5. **cc-switch 官方条目的凭证是收纳式管理**：切到第三方时 auth.json 被收进 `~/.cc-switch/codex_oauth_auth.json` / `codex-login-stash.json`，切回时自动恢复，**不是登录过期**。判断账号是否真失效看 refresh_token 刷新记录（文件 mtime + id_token 的 exp）。
6. **上下文压缩**：从大上下文模型切到小的，恢复会话时可能出现 `context compacted`，内容仍在只是被摘要，属正常。
7. `dropping turn-scoped item for unknown turn id` 日志是 UI 投影层噪音，不影响 rollout 原始数据。
8. **Store 版路径带版本号**：`CODEX_APP_BIN` 一旦指向 `WindowsApps\OpenAI.Codex_<版本>_x64__...`，
   应用升级后就找不到可执行文件，重启桌面端会静默失败。所以脚本优先用 AUMID
   （`shell:AppsFolder\OpenAI.Codex_2p2nqsd0c76g0!App` 启动），`install.ps1` 每次都会重算这两个值。
9. **0.180 起 rollout 里的 `turn_context` 也会被读**：只改库能"打开对话"，但一压缩就报
   `Model not found`。详见第 11 节。
10. **启动项会被 Windows 悄悄禁用**（用户在"设置 → 应用 → 启动"里关过、或系统判定异常）：
    文件还在、日志却停在几天前，就是这个原因。查法：
    `(Get-ItemProperty HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder)."codex-repoint-watch.lnk"`
    首字节 `3` = 禁用，`2` = 启用。
11. **cc-switch「统一 Codex 会话历史」迁移只改 provider 不改 model**（上游 bug
    [#10688](https://github.com/farion1231/cc-switch/issues/10688)，三端通用，Linux 版同样触发）：
    切第三方后旧会话仍发 `gpt-*` 模型名报 invalid_request_error。本方案 repoint
    两颗钉子一起改，天然免疫；修复 PR #10689 截至 2027-01-02 未合并。详见第 12 节。

---

## 8. 回滚

- **数据回滚**：`~/.codex/backups/<时间戳>/` 里有每次写库前的 `state_5.sqlite`、
  `.codex-global-state.sqlite`（含 -wal/-shm），关桌面端后整组拷回即可。
- **停自动化（不删）**：
  - Linux：`systemctl --user disable --now codex-repoint-watch`
  - Windows：`windows\uninstall.ps1`（会注销 `CodexRepointWatch` 计划任务 + 删除启动文件夹快捷方式）
- 只停计划任务、保留启动文件夹：
  `Unregister-ScheduledTask -TaskName CodexRepointWatch -Confirm:$false`
- **恢复 remote-control 循环抑制**：
  - Linux：删 `~/.local/share/applications/chatgpt.desktop` 与
    `~/.config/environment.d/99-codex-remote-control.conf`
  - Windows：删用户环境变量 `CODEX_INTERNAL_APP_SERVER_REMOTE_CONTROL_DISABLED`

---

## 9. 安全提醒

- `config.toml` 与 cc-switch 数据库中的 API key 均为**明文**。本次排查中
  coderapi.vip 与百炼两把 key 已多次出现在终端输出/日志中，**建议尽快轮换**。
- 备份目录 `~/.codex/backups/` 会随切换累积（每次约 33MB），可定期清理旧的。
- 脚本只 UPDATE `threads` 表、「最近使用」设置，以及会话 JSONL 的最后一条 `turn_context`
  （等长就地改写，旧值留档在备份目录），**从不 DELETE 会话**；
  任何会话消失都可用 7.2 的日志查询核实（`thread/delete` RPC 记录）。

---

## 10. 本次实战记录（2026-12-20，供追溯）

| 时间 | 事件 |
|---|---|
| 19:21 | 症状确认：`deepseek-v4.1-flash-1017` 在中转站 503，重试 5/5，界面重连 |
| 19:30 | 根因二确认：Remote Control 每秒重连（未登录），env 变量抑制后 62→2 条/30s |
| 19:44 | 首次批量修复：19 个死会话重指 `custom/gpt-5.6-sol`，端到端验证通过 |
| 20:09 | 守护服务上线（systemd），无操作/修复两条路径实测通过 |
| 20:17 | **真实场景自动触发**：切百炼 → 6 秒内 22 个会话自动重指 `deepseek-v4.1-flash-1017` |
| 20:19 | 百炼平台 `qwen3.8-flash` 端到端验证通过（含 xhigh 档位） |
| 2027-01-02 21:32 | 真实切换（原生 gpt-6.2-sol → 百炼）：守护 2 秒重指 35 个会话 |
| 2027-01-02 21:37 | **发现分叉盲区**：多智能体分叉会话不在 threads 表，钉着 gpt-6.2-sol → `Failed to run pre-sampling compact` |
| 2027-01-02 21:56 | 隔离实验验证：补 threads 行被 0.180 校验拒绝；追加 turn_context 通过真实代码路径压测 → 生产修复 2 个分叉并回验 |
| 2027-01-02 22:05 | Linux 侧分叉修复与上游 12-30 rollout 补丁方案合流（rebase），统一采用「就地等长改写最后一条 turn_context」实现 |
| 2027-01-02 22:30 | 调研确认上游 cc-switch bug #10688（统一会话历史迁移不改线程级 model，三端通用），修复 PR #10689 未合并；已记录第 12 节及规避方法 |

---

## 11. 0.180 回归事故：改完库还是不能继续（2026-12-30）

### 11.1 现象
本方案 12-20 上线后一直正常，12-30 又"失效"了：
- 在 cc-switch 切到阿里百炼 `qwen4-max`，`config.toml` 已更新；
- 旧会话打开后一发消息就报 **`Model not found: gpt-6.3-astra`**，或
  **`Failed to run pre-sampling compact`**；
- `repoint-watch.log` 的最后一条记录停在 **12-24 10:54**——守护已经 6 天没运行过。

两个独立问题叠在一起，任一没修好都会复发。

### 11.2 根因一：0.180 起压缩请求读 rollout 里的 `turn_context`
Codex 0.180 的 **pre-sampling compact**（发消息前先压缩上下文）不再只信数据库，
它会从会话 JSONL（`~/.codex/sessions/**/rollout-*.jsonl`）里
**最后一条 `turn_context`** 取 `model` / `model_provider`。

于是出现了"能打开、能看到历史、一发消息就炸"的怪现象：
`state_5.sqlite` 已重指到 `custom/qwen4-max`，但 JSONL 最后那条 `turn_context`
还钉着 `gpt-6.3-astra`，压缩请求就拿旧模型去问新平台。

**对照实验**（全程在 `%LOCALAPPDATA%\Temp\opencode\codexhome-test-*` 副本上做，
不碰真实数据，用 `codex exec resume <id>` 复现）：

| 操作 | 结果 |
|---|---|
| 只改 `state_5.sqlite` | 压缩失败，报 `Model not found: gpt-6.3-astra` |
| 只改 JSONL 最后一条 `turn_context` | 压缩成功，`turn_usage_record model=qwen4-max`，正常出话 |

结论：两处都要改。

**实现要点（`codex-repoint` 新增部分）：**
- `plan_rollout_patch()`：从 threads 表读到 `rollout_path`，逐行扫描找到最后一条
  `turn_context`，只改它的 `model`（`effort` 若超出新模型支持范围则一并降级），
  **历史消息、工具调用、附件一个字节都不动**；
- 优先**等长改写**：新值短于旧值时用行尾空格补齐，文件总字节数不变
  ——这样 `thread_history_1.sqlite` 里的字节游标仍然有效，不用重建投影。
  实测：997 行、2 412 571 字节，改完字节数不变、每行仍是合法 JSON；
- 实在等长不了（新值更长，例如 `gpt-6.3-astra` → `ccs-pfea2e3/qwen4-max`，+12 字节）才
  把该会话的 `thread_history_projection_state` 游标**归零**，让 Codex 自己重建投影；
- 旧值写进备份目录的 `rollout-turn-context-orig.jsonl`，可逐条回退；
- 落盘走「临时文件 + `os.replace` 原子替换」：要么是旧内容、要么是新内容，
  不会因为写到一半失败把整条会话日志写坏（rollout 是唯一的历史底本）；
- `--no-rollout-patch` 可关闭（排障时用，只改库）。

### 11.3 根因二：启动项被 Windows 悄悄禁用
启动文件夹里的 `codex-repoint-watch.lnk` **文件还在**，但
`HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder`
里这项记录的首字节是 `3`（=已禁用），所以开机根本不执行。
没有报错、没有任何提示，只有日志时间戳停在原地。

**为什么会被禁用**：用户在"设置 → 应用 → 启动"里关过、任务管理器里禁用过，
或系统把启动失败的应用自动拉黑。

**修法（`install.ps1` 已改）：**
1. 注册计划任务 `CodexRepointWatch`：**每 5 分钟重复触发**，Python 以 pythonw 无窗口运行，
   `MultipleInstances=IgnoreNew` 防重入，`StartWhenAvailable` 补跑错过的触发；
   计划任务**不受启动文件夹那个开关影响**；
2. 启动文件夹快捷方式保留（开机后立刻起，不用等最多 5 分钟）；
3. 安装时检查 `StartupApproved`，发现被禁用就写回 `02 00 00 ...` 重新启用；
4. 守护自身加**启动自检**（`CODEX_REPOINT_NO_STARTUP=1` 可关）和
   **每 10 分钟兜底体检**（`CODEX_REPOINT_RECONCILE_SEC`，默认 600 秒；
   两次修复间有 900 秒冷却 `CODEX_REPOINT_COOLDOWN_SEC`）。
   即使某次切换漏了，最多 10 分钟也会被体检捞回来，不用等下次切供应商。

> 非管理员坑：`Register-ScheduledTask -AtLogOn` 会报"拒绝访问"，
> `-AtLogOn -User yj` 还会报"参数错误 (7,20):UserId:yj"（要写 `域\用户` 或省略）。
> 所以这里只用重复触发，不需要提权。

### 11.4 本次执行记录

| 时间 | 事件 |
|---|---|
| 13:00 前后 | 定位守护已停 6 天；`StartupApproved` 首字节 `3` 证实启动项被禁用 |
| 13:05 | 副本实验确认 0.180 压缩读 JSONL 最后一条 `turn_context` |
| 13:07 | 首次全量修复：备份 `backups/20261230-130703`，重指 27 个会话、2 处最近使用、补 13 条 `turn_context` |
| 13:08 | `codex features enable suppress_model_change_announcements` |
| 13:10 | 重跑 `install.ps1`：计划任务 `CodexRepointWatch` 注册成功并运行；启动自检又捞到 1 个漏网会话（`01a29721-d820`） |
| 13:11 | `--dry-run` 复查：0 个会话、0 条 `turn_context` 待修；`logs_2.sqlite` 里 `Model not found` 最后一条停在 12:54（修复前） |
| 13:22 | 守护升级到"补 patch 用原子写 + 冷却期记日志"版本并重启 |
| 21:32 | 定时体检真实触发：`所有会话均健康，无需处理（未触碰桌面端）`，全程无异常、无退出码非 0 |

### 11.5 下次再"失效"时的 3 步自查
```powershell
# 1) 守护活着吗？（应有一条 Running）
Get-ScheduledTask -TaskName CodexRepointWatch | Select TaskName,State
Get-Content "$env:USERPROFILE\.codex\repoint-watch.log" -Tail 20 -Encoding UTF8

# 2) 会话和 rollout 都干净吗？（应显示 0 个会话、0 条 turn_context）
codex-repoint --dry-run --auto

# 3) 桌面端到底报了什么？
#    查 logs_2.sqlite 里最近的 ERROR，看是 Model not found 还是 401/503
```
若第 1 步发现任务不存在或被禁用，直接重跑 `windows\install.ps1`（幂等，可反复执行）。

---

## 12. 上游 cc-switch bug：统一会话历史迁移不改线程级 model（2027-01-02）

### 12.1 现象与复现步骤

上游 Issue：[farion1231/cc-switch#10688](https://github.com/farion1231/cc-switch/issues/10688)。
报告环境为 **macOS + CC Switch 4.0.56**，但根因在三端共用的 Rust 后端
（`src-tauri/src/codex_history_migration.rs`），**Linux / Windows 版本同样会触发**，与操作系统无关。

Issue 原文的复现步骤：

1. 在 Codex 使用官方订阅，创建若干会话（线程级模型为 `gpt-6.2-sol`）；
2. 在 cc-switch 开启「统一 Codex 会话历史」，并勾选「迁入既有官方会话」；
3. 用 cc-switch 切到第三方供应商（如 DeepSeek）；
4. 回到旧会话发送任意消息；
5. 报错（invalid_request_error）：
   `The supported API model names are deepseek-flash, deepseek-v4-pro, but you passed gpt-6.2-sol.`

期望行为：迁移后旧会话跟随切换，用当前供应商的默认模型继续对话。
实际行为：旧会话把 OpenAI 的模型名原样发给第三方后端，直接续聊失败。

### 12.2 根因

迁移函数 `migrate_codex_state_db_provider_bucket_to` 只执行了：

```sql
UPDATE threads SET model_provider = ? WHERE model_provider IN (...)
```

即只把 `threads.model_provider` 从 `openai` 改成 `custom`，**没有同步处理
`threads.model` 列**。这正是本文第 1 节「两颗钉子」问题的变体：cc-switch
自己的迁移只拔了 provider 这颗钉子，model 那颗还钉在旧平台上。

> 与本仓库第 11 节的区别：#10688 是 **cc-switch 迁移逻辑**漏改数据库的 model 列；
> 第 11 节是 **Codex 0.180** 额外去读 rollout JSONL 里的 `turn_context`。
> 两者都会造成"切了供应商、旧会话仍用旧模型"，但病灶不同。

### 12.3 上游修复方案

修复 PR：[farion1231/cc-switch#10689](https://github.com/farion1231/cc-switch/pull/10689)
（`fix(codex): reset thread model when unifying official history`）：

- 在官方会话迁入统一桶（`maybe_migrate_codex_official_history_to_unified_bucket`）时，
  把迁移行的线程级 `model` 一并置为 `NULL`；
- Codex 续聊时回落到**当前供应商的默认模型**；
- 第三方桶之间互迁的路径保持原样，不动模型名。

截至 2027-01-02 该 PR 仍为 open 状态，尚未合并进 release。

### 12.4 对本仓库用户的规避方法

装了本方案的用户**不受此 bug 影响**——`codex-repoint` 本来就是两颗钉子一起改：

- 守护进程检测到切换后自动执行 `codex-repoint --auto`，把 `threads.model` 与
  `model_provider` 一起 UPDATE 成新平台真实存在的模型（比上游"置 NULL 回落默认"
  更进一步：直接重指到 config.toml 里的目标模型），并同步补 rollout 的 `turn_context`；
- 手动兜底：`codex-repoint --all`，或按《Linux方法清单》§5.4 单条 UPDATE。

**没装本方案**、又踩到该 bug 的临时手工修法（Linux，务必先关 Codex 桌面端）：

```bash
python3 - <<'EOF'
import sqlite3, os
c = sqlite3.connect(os.path.expanduser('~/.codex/state_5.sqlite'))
# 先看清楚哪些会话钉着 gpt-* 旧模型
for r in c.execute("select id,model_provider,model from threads where model like 'gpt-%'"):
    print(r)
# 确认后统一重指到当前供应商的模型（示例：custom / deepseek-v4-pro）
c.execute("update threads set model_provider='custom', model='deepseek-v4-pro' where model like 'gpt-%'")
c.commit()
EOF
```

注意：Codex ≥0.180 只改库还不够，长会话一压缩仍会报 `Model not found`
（rollout 里最后一条 `turn_context` 也钉着旧模型），完整修法见第 11 节。

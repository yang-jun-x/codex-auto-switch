# Linux 方法清单 —— Codex 多平台切换自动化

> 与《Codex平台切换自动化文档.md》配套；本清单聚焦 Linux 的完整操作方法。
> 本机（Ubuntu，Codex 桌面端 v0.173.0-alpha.4.1）已按此部署并实测通过。
> 最后更新：2026-12-20

---

## 0. 一页速览

```
问题    切换供应商后，旧会话钉着老模型/老 provider → 401/503 → 一直重连
方案    守护监听 config.toml → 变化时自动把坏会话重指到新平台（历史全保留）
安装    bash linux/install.sh          （幂等，可重复跑）
卸载    bash linux/uninstall.sh        （--purge 连脚本一起删）
日常    什么都不用做，cc-switch 切换即可
兜底    codex-repoint --dry-run / codex-repoint / --all / -p openai -m <模型>
日志    ~/.codex/repoint-watch.log
备份    ~/.codex/backups/<时间戳>/     （每次写库前自动备份）
```

---

## 1. 前置条件核对

- ☐ Codex/ChatGPT 桌面端已安装（存在 `/usr/share/applications/chatgpt.desktop`
      与 `/usr/bin/chatgpt`；路径不同也没关系，见 §3 的覆盖变量）
- ☐ cc-switch 已安装（`which cc-switch`），供应商已录入
- ☐ Python ≥ 3.11：`python3 -c 'import tomllib'` 无报错
      （Ubuntu 24.04+ 自带 3.12；旧系统 `sudo apt install python3`）
- ☐ systemd 用户会话可用：`systemctl --user is-system-running` 有输出
- ☐ 网络能直连或通过代理访问你的供应商 API

---

## 2. 安装（两种方式任选）

### 2.1 一键安装（推荐）

```bash
cd ~/practical-tips
bash linux/install.sh
```

脚本按顺序做 7 件事（全部幂等）：

| # | 动作 | 落点 |
|---|---|---|
| 1 | 检查 Python 3.11+ | — |
| 2 | 部署两个脚本（755） | `~/.local/bin/codex-repoint{,-watch}` |
| 3 | 确保 `~/.local/bin` 在 PATH | 必要时追加到 `~/.profile` 或 `~/.bashrc` |
| 4 | Remote Control 重连循环抑制 | `~/.local/share/applications/chatgpt.desktop`（覆盖 Exec）+ `~/.config/environment.d/99-codex-remote-control.conf` |
| 5 | 注册守护服务（开机自启、崩溃 3s 自拉起） | `~/.config/systemd/user/codex-repoint-watch.service` |
| 6 | 关闭"换模型"提示（可选，找不到 codex CLI 会跳过） | `config.toml [features] suppress_model_change_announcements = true` |
| 7 | 启动 + 回显日志验证 | — |

### 2.2 手动安装（理解每一步 / 特殊环境）

```bash
# ① 脚本
mkdir -p ~/.local/bin
install -m 755 codex-repoint codex-repoint-watch ~/.local/bin/

# ② Remote Control 抑制（桌面入口覆盖）
mkdir -p ~/.local/share/applications
sed 's|^Exec=chatgpt %U|Exec=env CODEX_INTERNAL_APP_SERVER_REMOTE_CONTROL_DISABLED=1 /usr/bin/chatgpt %U|' \
    /usr/share/applications/chatgpt.desktop > ~/.local/share/applications/chatgpt.desktop
update-desktop-database ~/.local/share/applications 2>/dev/null || true

# ③ Remote Control 抑制（environment.d，覆盖非 .desktop 启动的场景）
mkdir -p ~/.config/environment.d
echo 'CODEX_INTERNAL_APP_SERVER_REMOTE_CONTROL_DISABLED=1' \
    > ~/.config/environment.d/99-codex-remote-control.conf

# ④ systemd 用户服务（注意把 1000 换成 `id -u` 的输出）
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

# ⑤ 可选：关闭换模型提示
codex features enable suppress_model_change_announcements
```

> 环境变量说明（写在 service / shell 里均可）：
> - `CODEX_HOME`：Codex 数据目录，默认 `~/.codex`
> - `CODEX_APP_PROC`：进程匹配名，默认 `ChatGPT`
> - `CODEX_APP_BIN`：桌面端可执行文件，默认 `/usr/bin/chatgpt`
> - `DISPLAY` / `DBUS_SESSION_BUS_ADDRESS`：服务里重启 GUI 需要；
>   纯 Wayland 环境可加 `Environment=WAYLAND_DISPLAY=wayland-0`

---

## 3. 安装后验证清单

```bash
# ① 守护在跑
systemctl --user is-active codex-repoint-watch        # → active
tail -5 ~/.codex/repoint-watch.log                    # → "启动…监听 config.toml"

# ② 单实例锁生效（第二个实例应立即退出）
python3 ~/.local/bin/codex-repoint-watch              # → "已在运行，本实例退出"

# ③ 会话健康度预览（只读，绝对安全）
codex-repoint --dry-run

# ④ 官方体检
codex doctor --network-only                           # → 4 ok · 0 warn · 0 fail

# ⑤ 端到端最小验证（用当前 config 的模型跑一轮）
codex exec --skip-git-repo-check "只回复两个字：正常"

# ⑥ 触发演练：在 cc-switch 里随便切一次供应商，10 秒内应看到
tail -f ~/.codex/repoint-watch.log
#    → "检测到供应商切换: (…) -> (…)"
#    → "repoint 完成" 或 "所有会话均健康，无需处理（未触碰桌面端）"
```

本机实测参考值：切换检测延迟 ≤ 6s（1.5s 轮询 + 4s 防抖），修复 22 个会话 + 重启桌面端共约 3s。

---

## 4. 日常使用方法

### 4.1 全自动（默认，什么都不用做）

cc-switch 切换 → 等 5~10 秒 → 打开旧对话直接继续。
行为细则：

- 只修"坏"会话（provider 不符 / 模型不在新平台）；仍可用的保留原模型
- 桌面端开着 → 自动 关闭→备份→修复→重启；没开 → 修完不启动
- 目标模型在新平台不存在 → 拒绝执行并在日志列出可用模型
- **切换时若有对话正在生成，该轮会丢**（历史已落盘）；等回复结束再切

### 4.2 手动命令（兜底 / 特殊场景）

```bash
codex-repoint --dry-run                 # 预览：坏会话清单 + 重指计划
codex-repoint                           # 只修坏的（写库前询问关桌面端）
codex-repoint --all                     # 全部会话统一到当前模型
codex-repoint -m qwen3.8-max            # 指定目标模型
codex-repoint -p openai -m gpt-6.3-astra --restart   # 额度恢复切回原生
codex-repoint --no-validate             # 离线/校验端点不可用时跳过在线校验
codex-repoint --base-url <url> --token <key> -m <模型> --dry-run   # 演练任意平台
codex-repoint --auto                    # 守护同款行为（免确认）
```

### 4.3 服务管理

```bash
systemctl --user status  codex-repoint-watch     # 状态
systemctl --user restart codex-repoint-watch     # 改完脚本后重启生效
systemctl --user stop    codex-repoint-watch     # 临时停（切平台前不想被打扰）
journalctl --user -u codex-repoint-watch -n 50   # 服务级日志
tail -f ~/.codex/repoint-watch.log               # 业务日志（推荐）
```

> 改了 `~/.local/bin/` 下脚本后：watch 的改动需 `systemctl --user restart`；
> repoint 的改动即时生效（每次触发都是新进程）。
> 若你同时维护交付包（`~/practical-tips/`）里的母本，记得 `bash linux/install.sh` 重跑同步。

---

## 5. 排障速查（Linux 专用路径）

### 5.1 关键文件位置

| 文件 | 内容 |
|---|---|
| `~/.codex/config.toml` | 当前生效的 provider/model/base_url/key（cc-switch 写入） |
| `~/.codex/state_5.sqlite` → `threads` | 每个会话钉的 model + model_provider |
| `~/.codex/.codex-global-state.sqlite` → `settings` | UI「最近使用」模型列表等 |
| `~/.codex/logs_2.sqlite` → `logs` | Codex 全量运行日志（ts 为毫秒 epoch） |
| `~/.codex/sessions/**/*.jsonl` | 对话 rollout 原始记录（真相源，只增不改） |
| `~/.cc-switch/cc-switch.db` → `proxy_request_logs` | cc-switch 代理的每次请求流水（含 401/503 详情） |
| `~/.codex/repoint-watch.log` | 守护/重指日志 |
| `~/.codex/backups/<时间戳>/` | 每次写库前的自动备份 |

### 5.2 症状 → 定位 → 处理

| 症状 | 定位命令 | 处理 |
|---|---|---|
| 对话一直重连 | `tail -50 ~/.codex/repoint-watch.log`；查 logs_2.sqlite（§5.3） | `codex-repoint` |
| 守护没反应 | `systemctl --user status codex-repoint-watch` | `restart`；看 journalctl |
| 日志显示"拉取模型列表失败" | 手动 curl 该平台 `/models`（UA 必须 curl 风格） | 平台侧问题或 key 失效；重指仍按 provider 匹配执行 |
| 修复后某会话仍报错 | 单独查该会话钉子：§5.4 | 手动 UPDATE 或 `codex-repoint --all` |
| 切供应商后旧会话报 `but you passed gpt-*` / invalid_request_error | cc-switch「统一会话历史」迁移只改 provider 不改 model（上游 [#10688](https://github.com/farion1231/cc-switch/issues/10688)，三端通用，Linux 版同样触发） | `codex-repoint --all`；未装守护时按 §5.4 手动 UPDATE，详见主文档 §12 |
| 桌面端起不来 | `echo $DISPLAY`；`loginctl` | service 里 DISPLAY/DBUS 与实际会话对齐 |
| 桌面端被意外关闭 | repoint 只在"确需写库"时才关 App | 看日志确认触发原因；`stop` 服务临时规避 |

### 5.3 查 Codex 日志库（复制即用）

```bash
python3 - <<'EOF'
import sqlite3, datetime, os
db = os.path.expanduser('~/.codex/logs_2.sqlite')
c = sqlite3.connect(db)
def t(ts): return datetime.datetime.fromtimestamp(ts/1000).strftime('%m-%d %H:%M:%S')
print('--- 最近 ERROR/WARN ---')
for ts, lv, tg, b in c.execute(
        "select ts,level,target,feedback_log_body from logs "
        "where level in ('ERROR','WARN') order by id desc limit 15"):
    print(t(ts), lv, tg.split('::')[-1], '|', str(b)[-180:].replace('\n',' '))
EOF
```

错误特征对照：

| 日志特征 | 含义 |
|---|---|
| `503 No available channel for model X` | X 在当前平台无渠道（钉子会话） |
| `The supported API model names are ..., but you passed gpt-*` | 旧 OpenAI 模型名被发给第三方平台（钉子会话 / cc-switch 上游 #10688 迁移 bug，见 §5.2 与主文档 §12） |
| `model_not_found` | 同上 |
| `stream disconnected - retrying (n/5)` | 上述错误的重试表现，即"重连" |
| `Unknown model X is used` + `Failed to run pre-sampling compact` | 分叉会话（多智能体 agent thread）钉着失效模型——其钉子不在 threads 表而在 rollout 末尾 turn_context，新版 repoint 已自动覆盖 |
| `failed to connect to Responses WebSocket` | provider 误开 websocket；`codex doctor` 应显示 `supports websockets false` |
| `remote control requires ChatGPT authentication` 每秒刷 | 未登录 + Remote Control；环境变量抑制（§2 步骤④） |
| cc-switch 流水里 `401 认证失败…仍按第三方供应商的配置发出` | 切到官方但旧会话钉着第三方 → `codex-repoint -p openai -m <模型>` |

### 5.4 查/改单个会话的钉子

```bash
# 查
python3 - <<'EOF'
import sqlite3, os
c = sqlite3.connect(os.path.expanduser('~/.codex/state_5.sqlite'))
for r in c.execute("select id,model_provider,model,reasoning_effort,title "
                   "from threads order by updated_at_ms desc"):
    print(r[0][:13], r[1], r[2], r[3], '|', ' '.join(str(r[4] or '').split())[:30])
EOF

# 改（务必先关桌面端；单条示例）
# python3 -c "import sqlite3,os; c=sqlite3.connect(os.path.expanduser('~/.codex/state_5.sqlite')); \
#   c.execute(\"update threads set model_provider='custom', model='gpt-5.6-sol' where id='<完整id>'\"); c.commit()"
```

### 5.5 平台探活 / 余额

```bash
KEY='<你的key>'
# 模型列表（中转站在 Cloudflare 后，Python-urllib 默认 UA 会 403，curl 无此问题）
curl -sS '<base_url>/models' -H "Authorization: Bearer $KEY" | python3 -m json.tool | grep '"id"'
# new-api 系中转站余额：hard_limit_usd=剩余，total_usage=已用，access_until=0 不过期
curl -sS 'https://coderapi.vip/v1/dashboard/billing/subscription' -H "Authorization: Bearer $KEY"
# 端到端最小请求
curl -sS '<base_url>/responses' -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
  -d '{"model":"<模型>","stream":false,"input":"hi"}'
```

---

## 6. 回滚与数据恢复

```bash
# 停自动化（保留脚本与数据）
systemctl --user disable --now codex-repoint-watch
bash linux/uninstall.sh            # 彻底移除自启/覆盖/unit
bash linux/uninstall.sh --purge    # 连脚本一起删

# 数据回滚（恢复某次写库前的状态）
pkill -f 'ChatGPT'                        # 先关桌面端
ls ~/.codex/backups/                      # 找时间戳
cp ~/.codex/backups/<时间戳>/state_5.sqlite*            ~/.codex/
cp ~/.codex/backups/<时间戳>/.codex-global-state.sqlite* ~/.codex/
# 重新打开桌面端
```

---

## 7. 与 Windows 版的对应关系

| 事项 | Linux | Windows |
|---|---|---|
| 一键安装 | `bash linux/install.sh` | `powershell -ExecutionPolicy Bypass -File windows\install.ps1` |
| 卸载 | `bash linux/uninstall.sh [--purge]` | `windows\uninstall.ps1` |
| 守护自启 | systemd 用户服务（`Restart=always`） | 启动文件夹 .lnk（pythonw 无窗口）+ 脚本内单实例锁 |
| 进程查杀 | `pgrep/pkill -f ChatGPT` | `tasklist` / `taskkill /IM ChatGPT.exe /T /F` |
| 启动桌面端 | `setsid /usr/bin/chatgpt` | `DETACHED_PROCESS` 启动探测到的 `ChatGPT.exe` |
| 文件锁 | `fcntl.flock` | `msvcrt.locking` |
| Remote Control 抑制 | .desktop 覆盖 + environment.d | 用户级环境变量（install.ps1 设置） |
| 数据/备份/日志路径 | `~/.codex/…` | `C:\Users\<你>\.codex\…`（结构完全一致） |

两份核心脚本是**同一套代码**，`sys.platform` 自动分流，行为一致。

---

## 8. 安全与卫生

- ☐ `config.toml`、cc-switch 库中的 API key 均为明文，泄漏过就轮换
- ☐ `~/.codex/backups/` 每次写库约 33MB，定期清理：
      `find ~/.codex/backups -maxdepth 1 -mtime +14 -exec rm -rf {} +`
- ☐ `repoint-watch.log` 无限增长，可加 logrotate 或定期清空
- ☐ 脚本只 UPDATE 从不 DELETE 会话；若发现会话消失，用 §5.3 查
      `thread/delete` RPC 记录（通常是桌面端 UI 里手动删的）

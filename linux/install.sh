#!/usr/bin/env bash
# ============================================================
# Codex 平台切换自动化 —— Linux 一键安装
#
# 功能：
#   1. 检查 Python 3.11+
#   2. 部署 codex-repoint / codex-repoint-watch 到 ~/.local/bin
#   3. 确保 ~/.local/bin 在 PATH 中
#   4. 桌面入口覆盖 + environment.d：抑制 Remote Control 重连循环
#   5. 注册 systemd 用户服务（登录自启、崩溃自拉起）
#   6. 可选：关闭换模型提示 (suppress_model_change_announcements)
#   7. 启动并验证
#
# 用法： bash install.sh          （幂等，可重复执行）
# 卸载： bash uninstall.sh
# ============================================================
set -euo pipefail

ok()   { echo -e "\033[32m[ok]\033[0m $*"; }
warn() { echo -e "\033[33m[!]\033[0m $*"; }
die()  { echo -e "\033[31m[x]\033[0m $*" >&2; exit 1; }

SRC_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$HOME/.local/bin"
UNIT_DIR="$HOME/.config/systemd/user"
UID_N="$(id -u)"

# ---------- 1) Python ----------
PY=""
for cand in python3 python; do
    if command -v "$cand" >/dev/null 2>&1 && "$cand" -c 'import tomllib' 2>/dev/null; then
        PY="$cand"; break
    fi
done
[ -n "$PY" ] || die "需要 Python 3.11+（含 tomllib）。请先安装，例如: sudo apt install python3"
ok "Python: $($PY --version 2>&1) ($PY)"

# ---------- 2) 部署脚本 ----------
mkdir -p "$BIN"
install -m 755 "$SRC_ROOT/codex-repoint"      "$BIN/codex-repoint"
install -m 755 "$SRC_ROOT/codex-repoint-watch" "$BIN/codex-repoint-watch"
ok "脚本已部署到 $BIN"

# ---------- 3) PATH ----------
if ! echo "$PATH" | tr ':' '\n' | grep -qx "$BIN"; then
    for rc in "$HOME/.profile" "$HOME/.bashrc"; do
        [ -f "$rc" ] || continue
        if grep -q '\.local/bin' "$rc" 2>/dev/null; then
            ok "$rc 已包含 .local/bin，跳过"
            break
        fi
        echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$rc"
        ok "已把 $BIN 追加到 $rc（新终端生效）"
        break
    done
else
    ok "PATH 已包含 $BIN"
fi

# ---------- 4) Remote Control 抑制 ----------
SYS_DESKTOP="/usr/share/applications/chatgpt.desktop"
USER_DESKTOP_DIR="$HOME/.local/share/applications"
if [ -f "$SYS_DESKTOP" ]; then
    mkdir -p "$USER_DESKTOP_DIR"
    sed 's|^Exec=chatgpt %U|Exec=env CODEX_INTERNAL_APP_SERVER_REMOTE_CONTROL_DISABLED=1 /usr/bin/chatgpt %U|' \
        "$SYS_DESKTOP" > "$USER_DESKTOP_DIR/chatgpt.desktop"
    command -v update-desktop-database >/dev/null 2>&1 \
        && update-desktop-database "$USER_DESKTOP_DIR" 2>/dev/null || true
    ok "桌面入口覆盖: $USER_DESKTOP_DIR/chatgpt.desktop"
else
    warn "未找到 $SYS_DESKTOP，跳过桌面入口覆盖（若桌面端装在别处，请用 environment.d 方式，见下）"
fi
mkdir -p "$HOME/.config/environment.d"
echo 'CODEX_INTERNAL_APP_SERVER_REMOTE_CONTROL_DISABLED=1' \
    > "$HOME/.config/environment.d/99-codex-remote-control.conf"
ok "environment.d 已写入（对 systemd 用户会话启动的 GUI 生效）"

# ---------- 5) systemd 用户服务 ----------
mkdir -p "$UNIT_DIR"
cat > "$UNIT_DIR/codex-repoint-watch.service" <<EOF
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
Environment=DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$UID_N/bus

[Install]
WantedBy=default.target
EOF
systemctl --user daemon-reload
systemctl --user enable --now codex-repoint-watch
sleep 2
systemctl --user is-active --quiet codex-repoint-watch \
    && ok "守护服务 active（已设开机自启）" \
    || die "守护服务启动失败: journalctl --user -u codex-repoint-watch -n 30"

# ---------- 6) 关闭换模型提示（可选） ----------
CODEX_CLI=""
for cand in codex /usr/lib/chatgpt/resources/codex; do
    command -v "$cand" >/dev/null 2>&1 && { CODEX_CLI="$cand"; break; }
    [ -x "$cand" ] && { CODEX_CLI="$cand"; break; }
done
if [ -n "$CODEX_CLI" ]; then
    "$CODEX_CLI" features enable suppress_model_change_announcements >/dev/null 2>&1 \
        && ok "已启用 suppress_model_change_announcements" \
        || warn "suppress_model_change_announcements 设置失败（不影响主功能）"
else
    warn "未找到 codex CLI，跳过换模型提示设置（可日后手动: codex features enable suppress_model_change_announcements）"
fi

# ---------- 7) 验证 ----------
echo
ok "安装完成。守护日志末尾："
tail -n 4 "$HOME/.codex/repoint-watch.log" 2>/dev/null | sed 's/^/    /' || warn "日志尚未生成"
echo
echo "常用命令："
echo "  codex-repoint --dry-run                 # 预览会话健康度"
echo "  tail -f ~/.codex/repoint-watch.log      # 看守护干活"
echo "  systemctl --user status codex-repoint-watch"
echo
echo "以后在 cc-switch 里切换供应商即可，旧会话自动重指，无需手动操作。"

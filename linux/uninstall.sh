#!/usr/bin/env bash
# ============================================================
# Codex 平台切换自动化 —— Linux 卸载
# 用法: bash uninstall.sh [--purge]
#   默认   : 停服务、删自启、删桌面覆盖与 environment.d（脚本文件保留）
#   --purge: 连同 ~/.local/bin 下的两个脚本一并删除
# 注意: 不会动 ~/.codex 下的任何数据与备份
# ============================================================
set -uo pipefail

ok()   { echo -e "\033[32m[ok]\033[0m $*"; }
warn() { echo -e "\033[33m[!]\033[0m $*"; }

# 1) 停止并注销 systemd 用户服务
if systemctl --user list-unit-files 2>/dev/null | grep -q codex-repoint-watch; then
    systemctl --user disable --now codex-repoint-watch 2>/dev/null \
        && ok "守护服务已停止并取消自启" \
        || warn "服务停止失败（可能本就未运行）"
fi
rm -f "$HOME/.config/systemd/user/codex-repoint-watch.service"
systemctl --user daemon-reload 2>/dev/null || true
ok "unit 文件已删除"

# 2) 删除桌面入口覆盖（恢复系统默认启动方式）
if [ -f "$HOME/.local/share/applications/chatgpt.desktop" ]; then
    rm -f "$HOME/.local/share/applications/chatgpt.desktop"
    command -v update-desktop-database >/dev/null 2>&1 \
        && update-desktop-database "$HOME/.local/share/applications" 2>/dev/null || true
    ok "桌面入口覆盖已删除"
fi

# 3) 删除 environment.d
if [ -f "$HOME/.config/environment.d/99-codex-remote-control.conf" ]; then
    rm -f "$HOME/.config/environment.d/99-codex-remote-control.conf"
    ok "environment.d 配置已删除（Remote Control 抑制取消）"
fi

# 4) 可选：删除脚本本体
if [ "${1:-}" = "--purge" ]; then
    rm -f "$HOME/.local/bin/codex-repoint" "$HOME/.local/bin/codex-repoint-watch"
    ok "脚本已从 ~/.local/bin 删除"
else
    warn "脚本保留在 ~/.local/bin（彻底删除请加 --purge）"
fi

echo
ok "卸载完成。~/.codex 下的数据、日志与 backups/ 备份均未触碰。"

<#
 Codex 平台切换自动化 —— Windows 卸载
 用法: powershell -ExecutionPolicy Bypass -File uninstall.ps1
#>
$ErrorActionPreference = "SilentlyContinue"

# 1) 停止守护进程
Get-CimInstance Win32_Process -Filter "Name like 'python%'" |
    Where-Object { $_.CommandLine -like "*codex-repoint-watch*" } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force; Write-Host "[ok] 已停止守护进程 PID $($_.ProcessId)" }

# 2) 删除登录自启
$lnk = Join-Path ([Environment]::GetFolderPath("Startup")) "codex-repoint-watch.lnk"
if (Test-Path $lnk) { Remove-Item $lnk -Force; Write-Host "[ok] 已删除自启动项" }

# 3) 删除环境变量（如需保留 Remote Control 抑制，注释掉这行）
[Environment]::SetEnvironmentVariable("CODEX_INTERNAL_APP_SERVER_REMOTE_CONTROL_DISABLED", $null, "User")
Write-Host "[ok] 已移除环境变量 CODEX_INTERNAL_APP_SERVER_REMOTE_CONTROL_DISABLED"

# 4) 脚本文件保留在 %USERPROFILE%\.local\bin，如需彻底删除：
#    Remove-Item "$env:USERPROFILE\.local\bin\codex-repoint*" -Force
Write-Host ""
Write-Host "卸载完成（脚本文件保留在 %USERPROFILE%\.local\bin，可手动删除）"

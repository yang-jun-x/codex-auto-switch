<#
 Codex 平台切换自动化 —— Windows 一键安装
 功能：
   1. 部署 codex-repoint / codex-repoint-watch 到 %USERPROFILE%\.local\bin
   2. 把该目录加入用户 PATH（可直接敲 codex-repoint）
   3. 设置用户级环境变量关闭 Remote Control 重连循环
   4. 注册登录自启动的无窗口守护（启动文件夹 + pythonw）
   5. 立即启动守护

 前置要求：
   · Python 3.11+（python.org 安装时勾选 Add to PATH）
   · 已安装 Codex/ChatGPT 桌面端 与 cc-switch

 用法：右键本文件 -> 使用 PowerShell 运行
   或: powershell -ExecutionPolicy Bypass -File install.ps1
#>
$ErrorActionPreference = "Stop"

function Ok($m)  { Write-Host "[ok] $m" -ForegroundColor Green }
function Warn($m){ Write-Host "[!] $m" -ForegroundColor Yellow }
function Die($m) { Write-Host "[x] $m" -ForegroundColor Red; exit 1 }

# 0) 检查 Python >= 3.11（脚本依赖 tomllib）
$py = Get-Command python -ErrorAction SilentlyContinue
if (-not $py) { Die "未找到 python。请安装 Python 3.11+ 并勾选 'Add python.exe to PATH'" }
python -c "import tomllib" 2>$null
if ($LASTEXITCODE -ne 0) { Die "Python 版本过低（需要 3.11+，缺 tomllib）: $(python --version)" }
Ok "Python $(python --version 2>&1)"

# 1) 部署脚本
$bin     = Join-Path $env:USERPROFILE ".local\bin"
$srcRoot = Split-Path -Parent $PSScriptRoot
New-Item -ItemType Directory -Force -Path $bin | Out-Null
Copy-Item (Join-Path $srcRoot "codex-repoint")      $bin -Force
Copy-Item (Join-Path $srcRoot "codex-repoint-watch") $bin -Force
Copy-Item (Join-Path $PSScriptRoot "codex-repoint.cmd") $bin -Force
Ok "脚本已部署到 $bin"

# 2) 加入用户 PATH
$userPath = [Environment]::GetEnvironmentVariable("Path", "User")
if ($userPath -notlike "*$bin*") {
    [Environment]::SetEnvironmentVariable("Path", ($userPath.TrimEnd(';') + ";" + $bin), "User")
    Ok "已把 $bin 加入用户 PATH（新开的终端生效）"
} else {
    Ok "PATH 已包含 $bin"
}

# 3) 关闭 Remote Control 重连循环（未登录 ChatGPT 时桌面端每秒重试的根源）
[Environment]::SetEnvironmentVariable("CODEX_INTERNAL_APP_SERVER_REMOTE_CONTROL_DISABLED", "1", "User")
Ok "已设置 CODEX_INTERNAL_APP_SERVER_REMOTE_CONTROL_DISABLED=1（对新启动的桌面端生效）"

# 4) 启动文件夹注册无窗口自启
$pythonw = Join-Path (Split-Path $py.Source) "pythonw.exe"
if (-not (Test-Path $pythonw)) { Warn "未找到 pythonw.exe，退化为 python（会有控制台窗口）"; $pythonw = $py.Source }
$watcher = Join-Path $bin "codex-repoint-watch"
$startup = [Environment]::GetFolderPath("Startup")

# 先停掉可能存在的旧实例
Get-CimInstance Win32_Process -Filter "Name like 'python%'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like "*codex-repoint-watch*" } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

$lnkPath = Join-Path $startup "codex-repoint-watch.lnk"
$ws  = New-Object -ComObject WScript.Shell
$lnk = $ws.CreateShortcut($lnkPath)
$lnk.TargetPath       = $pythonw
$lnk.Arguments        = "`"$watcher`""
$lnk.WorkingDirectory = $bin
$lnk.Description      = "Codex auto repoint watcher (cc-switch companion)"
$lnk.Save()
Ok "已创建登录自启: $lnkPath"

# 5) 立即启动
Start-Process $pythonw -ArgumentList "`"$watcher`"" -WorkingDirectory $bin
Start-Sleep 3
$logFile = Join-Path $env:USERPROFILE ".codex\repoint-watch.log"
if (Test-Path $logFile) {
    Ok "守护已启动，最新日志："
    Get-Content $logFile -Tail 4 | ForEach-Object { Write-Host "    $_" }
} else {
    Warn "日志尚未生成，请稍后查看: $logFile"
}

Write-Host ""
Write-Host "安装完成。以后在 cc-switch 里切换供应商后无需任何手动操作。" -ForegroundColor Cyan
Write-Host "手动命令: codex-repoint --dry-run   （预览哪些会话会被重指）"
Write-Host "卸载:     windows\uninstall.ps1"

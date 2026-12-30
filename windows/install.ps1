<#
 Codex 平台切换自动化 —— Windows 一键安装
 功能：
   1. 部署 codex-repoint / codex-repoint-watch 到 %USERPROFILE%\.local\bin
   2. 把该目录加入用户 PATH（可直接敲 codex-repoint）
   3. 设置用户级环境变量关闭 Remote Control 重连循环
   4. 注册计划任务 codex-repoint-watch（登录启动 + 每 10 分钟续命，pythonw 无窗口）
   5. 关掉"已切换模型"的 resume 提示
   6. 立即启动守护并跑一次启动自检

 可重复执行（幂等）：脚本改完、或自启动又失效了，直接再跑一遍即可。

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
# Store 版 Codex 位于 WindowsApps，通用路径搜索找不到；记录当前安装路径。
# 注意：WindowsApps 路径带版本号，升级一次就失效——所以同时记 AUMID，
# 脚本重启桌面端时会优先用 AUMID（版本无关）。
$appBin = Get-CimInstance Win32_Process -Filter "Name='ChatGPT.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.ExecutablePath -and (Test-Path -LiteralPath $_.ExecutablePath) } |
    Select-Object -First 1 -ExpandProperty ExecutablePath
$pkg = Get-AppxPackage -Name OpenAI.Codex -ErrorAction SilentlyContinue | Select-Object -First 1
if ($pkg) {
    $cand = Join-Path $pkg.InstallLocation "app\ChatGPT.exe"
    if (Test-Path -LiteralPath $cand) { $appBin = $cand }
    $aumid = $pkg.PackageFamilyName + "!App"
    [Environment]::SetEnvironmentVariable("CODEX_APP_AUMID", $aumid, "User")
    Ok "已记录 AUMID: $aumid（版本无关，升级不会失效）"
}
if ($appBin) {
    [Environment]::SetEnvironmentVariable("CODEX_APP_BIN", $appBin, "User")
    Ok "已记录桌面端路径: $appBin"
} else {
    Warn "未检测到运行中的桌面端；若自动重启失败，请设置 CODEX_APP_BIN"
}

# 4) 自启动：计划任务（定时续命）+ 启动文件夹（开机立刻起）
#    为什么不再只靠启动文件夹：Windows 会把启动项记进
#    HKCU\...\Explorer\StartupApproved\StartupFolder，被禁用后就是
#    "文件还在、但永不启动"（本机 2026-12-24 起就是这么失效的）。
#    计划任务不受那个开关影响；两者并存，脚本自身的单实例锁保证只有一个守守护。
#    注意：非管理员也能注册"重复触发"的任务，但 AtLogOn 触发器需要管理员权限，
#    所以这里用「每 5 分钟重复触发」当续命——开机后最多 5 分钟内必定拉起。
$pythonw = Join-Path (Split-Path $py.Source) "pythonw.exe"
if (-not (Test-Path $pythonw)) { Warn "未找到 pythonw.exe，退化为 python（会有控制台窗口）"; $pythonw = $py.Source }
$watcher = Join-Path $bin "codex-repoint-watch"
$startup = [Environment]::GetFolderPath("Startup")

# 先停掉可能存在的旧实例
Get-CimInstance Win32_Process -Filter "Name like 'python%'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like "*codex-repoint-watch*" } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

$taskName = "CodexRepointWatch"
$taskOk = $false
try {
    $action = New-ScheduledTaskAction -Execute $pythonw -Argument "`"$watcher`""
    $tRepeat = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) `
        -RepetitionInterval (New-TimeSpan -Minutes 5)
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" `
        -LogonType Interactive -RunLevel Limited
    $set = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew `
        -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit (New-TimeSpan -Seconds 0)
    Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $tRepeat `
        -Settings $set -Principal $principal -Force `
        -Description "Codex auto repoint watcher (cc-switch companion)" | Out-Null
    $taskOk = $true
    Ok "已注册计划任务 $taskName（每 5 分钟续命，守护挂了会自动拉起）"
} catch {
    Warn "注册计划任务失败：$($_.Exception.Message)（继续用启动文件夹方案）"
}

# 启动文件夹快捷方式：开机立刻启动（即使被系统禁用，也有计划任务兜底）
$lnkPath = Join-Path $startup "codex-repoint-watch.lnk"
$ws  = New-Object -ComObject WScript.Shell
$lnk = $ws.CreateShortcut($lnkPath)
$lnk.TargetPath       = $pythonw
$lnk.Arguments        = "`"$watcher`""
$lnk.WorkingDirectory = $bin
$lnk.Description      = "Codex auto repoint watcher (cc-switch companion)"
$lnk.Save()
Ok "已创建开机自启: $lnkPath"

# 如果之前被 Windows 的"启动应用"开关关掉过，这里重新打开（0x02=启用）
try {
    $key = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder"
    if (Test-Path $key) {
        $cur = (Get-ItemProperty -Path $key -Name "codex-repoint-watch.lnk" -ErrorAction SilentlyContinue)."codex-repoint-watch.lnk"
        if ($cur -and $cur[0] -ne 2) {
            Set-ItemProperty -Path $key -Name "codex-repoint-watch.lnk" `
                -Value ([byte[]](2,0,0,0,0,0,0,0,0,0,0,0))
            Ok "已重新启用被系统禁用的启动项"
        }
    }
} catch { }

# 4.1) 关掉"已切换模型"提示（0.180 每次 resume 都会弹，纯噪音）
$cli = Join-Path (Split-Path $appBin) "resources\codex.exe"
if (-not (Test-Path $cli)) { $cli = "codex" }
try {
    & $cli features enable suppress_model_change_announcements 2>$null | Out-Null
    Ok "已启用 suppress_model_change_announcements"
} catch {
    Warn "启用 suppress_model_change_announcements 失败（可手动执行）"
}

# 5) 立即启动
if (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue) {
    Start-ScheduledTask -TaskName $taskName
} else {
    Start-Process $pythonw -ArgumentList "`"$watcher`"" -WorkingDirectory $bin
}
Start-Sleep 4
$logFile = Join-Path $env:USERPROFILE ".codex\repoint-watch.log"
if (Test-Path $logFile) {
    Ok "守护已启动，最新日志："
    Get-Content $logFile -Tail 6 -Encoding UTF8 | ForEach-Object { Write-Host "    $_" }
} else {
    Warn "日志尚未生成，请稍后查看: $logFile"
}

Write-Host ""
Write-Host "安装完成。以后在 cc-switch 里切换供应商后无需任何手动操作。" -ForegroundColor Cyan
Write-Host "手动命令: codex-repoint --dry-run   （预览哪些会话会被重指）"
Write-Host "卸载:     windows\uninstall.ps1"

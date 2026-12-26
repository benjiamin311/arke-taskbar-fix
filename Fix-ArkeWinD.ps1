[CmdletBinding()]
param(
    [switch]$Uninstall,
    [switch]$Status
)

$ErrorActionPreference = 'Stop'
$Root        = 'C:\ProgramData\ArkeWinDGuard'
$Exe         = Join-Path $Root 'ArkeWinDGuard.exe'
$RunKey      = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$RunName     = 'ArkeWinDGuard'
$LnkPath     = Join-Path ([Environment]::GetFolderPath('Startup')) 'ArkeWinDGuard.lnk'
$LogPath     = Join-Path $Root 'guard.log'
$BundledExe  = Join-Path $PSScriptRoot 'win-d-guard\ArkeWinDGuard.exe'
$BundledSrc  = Join-Path $PSScriptRoot 'win-d-guard\ArkeWinDGuard.cs'

function Get-GuardProc {
    Get-Process -Name 'ArkeWinDGuard' -ErrorAction SilentlyContinue
}

function Show-Status {
    Write-Host ''
    Write-Host '=== Win+D 守护状态 ===' -ForegroundColor Cyan
    $p = Get-GuardProc
    if ($p) {
        Write-Host ("  [OK] 守护进程运行中 PID={0} 内存={1}MB" -f $p.Id, [math]::Round($p.WorkingSet64 / 1MB)) -ForegroundColor Green
    } else {
        Write-Host '  [!!] 守护进程未运行 —— 现在按 Win+D 会让外壳崩溃' -ForegroundColor Yellow
    }
    $run = $null
    try { $run = (Get-ItemProperty -Path $RunKey -Name $RunName -ErrorAction Stop).$RunName } catch { }
    if ($run) { Write-Host ("  [OK] 开机自启(Run): {0}" -f $run) -ForegroundColor Green }
    else { Write-Host '  [!!] 未写入 HKCU Run 自启项' -ForegroundColor Yellow }
    if (Test-Path -LiteralPath $LnkPath) { Write-Host ("  [OK] 启动文件夹快捷方式: {0}" -f $LnkPath) -ForegroundColor Green }
    else { Write-Host '  [!!] 启动文件夹没有快捷方式（Arke 升级会清 Run 项，建议补上）' -ForegroundColor Yellow }
    if (Test-Path -LiteralPath $LogPath) {
        Write-Host '  --- guard.log 最后 3 行 ---'
        Get-Content -LiteralPath $LogPath -Tail 3 | ForEach-Object { Write-Host ("      {0}" -f $_) }
    } else {
        Write-Host '  [--] 还没有日志（守护启动后会生成）' -ForegroundColor DarkGray
    }
    Write-Host ''
}

function Install-Guard {
    New-Item -ItemType Directory -Force -Path $Root | Out-Null

    # 已在运行且文件一致时不动它（运行中的 exe 无法覆盖）
    $same = $false
    if ((Test-Path -LiteralPath $Exe) -and (Test-Path -LiteralPath $BundledExe)) {
        $same = ((Get-FileHash -LiteralPath $Exe).Hash -eq (Get-FileHash -LiteralPath $BundledExe).Hash)
    }
    if ($same) {
        Write-Host '  已是最新版本，跳过复制' -ForegroundColor Gray
        $skipCopy = $true
    } else {
        $skipCopy = $false
    }

    if (Test-Path -LiteralPath $BundledExe) {
        if (-not $skipCopy) {
            $old = Get-GuardProc
            if ($old) {
                Stop-Process -Id $old.Id -Force -ErrorAction SilentlyContinue
                Start-Sleep -Milliseconds 800
                Write-Host '  已停止旧守护以更新程序' -ForegroundColor Gray
            }
            Copy-Item -LiteralPath $BundledExe -Destination $Exe -Force
            Write-Host '  已复制预编译的 ArkeWinDGuard.exe' -ForegroundColor Gray
        }
    } elseif (Test-Path -LiteralPath $BundledSrc) {
        $csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
        if (-not (Test-Path -LiteralPath $csc)) { throw '找不到 csc.exe，无法从源码编译守护程序' }
        & $csc /nologo /target:winexe /optimize+ "/out:$Exe" $BundledSrc | Out-Null
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $Exe)) { throw '守护程序编译失败' }
        Write-Host '  已从源码编译 ArkeWinDGuard.exe' -ForegroundColor Gray
    } else {
        throw '找不到 win-d-guard\ArkeWinDGuard.exe 或 .cs'
    }

    $p = Get-GuardProc
    if (-not $p) {
        Start-Process -FilePath $Exe
        Start-Sleep -Seconds 2
        $p = Get-GuardProc
        if ($p) { Write-Host ("  [OK] 守护已启动 PID={0}" -f $p.Id) -ForegroundColor Green }
        else { Write-Host '  [!!] 守护启动失败，请查看 guard.log' -ForegroundColor Red }
    } else {
        Write-Host ("  [OK] 守护已在运行 PID={0}" -f $p.Id) -ForegroundColor Green
    }

    New-ItemProperty -Path $RunKey -Name $RunName -Value ('"' + $Exe + '"') -PropertyType String -Force | Out-Null
    Write-Host '  [OK] 已写入 HKCU Run 自启项' -ForegroundColor Green

    $ws = New-Object -ComObject WScript.Shell
    $sc = $ws.CreateShortcut($LnkPath)
    $sc.TargetPath = $Exe
    $sc.WorkingDirectory = $Root
    $sc.Description = 'Arke Win+D guard'
    $sc.Save()
    Write-Host ("  [OK] 已创建启动文件夹快捷方式: {0}" -f $LnkPath) -ForegroundColor Green
}

function Uninstall-Guard {
    $p = Get-GuardProc
    if ($p) {
        Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
        Write-Host '  [OK] 已停止守护进程' -ForegroundColor Green
    } else {
        Write-Host '  [--] 守护进程本来就没在跑' -ForegroundColor DarkGray
    }
    try { Remove-ItemProperty -Path $RunKey -Name $RunName -ErrorAction Stop; Write-Host '  [OK] 已移除 Run 自启项' -ForegroundColor Green } catch { Write-Host '  [--] Run 自启项不存在' -ForegroundColor DarkGray }
    if (Test-Path -LiteralPath $LnkPath) { Remove-Item -LiteralPath $LnkPath -Force; Write-Host '  [OK] 已移除启动文件夹快捷方式' -ForegroundColor Green }
    Write-Host '  注意：卸载后按 Win+D 会再次触发 Arke 0.12.3 的 taskbar panic，外壳会退出。' -ForegroundColor Yellow
}

Write-Host ''
Write-Host '============================================' -ForegroundColor Cyan
Write-Host '  Arke Win+D 守护  (Arke Win+D Guard)' -ForegroundColor Cyan
Write-Host '============================================' -ForegroundColor Cyan

try {
    if ($Status) {
        Show-Status
    } elseif ($Uninstall) {
        Uninstall-Guard
        Write-Host ''
    } else {
        Install-Guard
        Show-Status
        Write-Host '  完成：现在按 Win+D 会安全地最小化 / 还原窗口，外壳不会再崩。' -ForegroundColor Green
        Write-Host ''
    }
    exit 0
}
catch {
    Write-Host ('  错误: ' + $_.Exception.Message) -ForegroundColor Red
    exit 1
}

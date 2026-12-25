<#
.SYNOPSIS
    Arke 外壳任务栏一键修复 — 修复桌面外壳 + 让全屏应用能隐藏任务栏

.DESCRIPTION
    适用于把 explorer.exe 替换为 Arke（S2C Rust Explorer）的 Windows 精简镜像。

    做两件事：
      1) 检查/拉起桌面外壳：explorer.exe(Arke) 进程、Progman、WorkerW、Shell_TrayWnd
      2) 把任务栏窗口从「始终置顶(WS_EX_TOPMOST)」降为普通窗口
         -> 全屏应用（Chrome F11 等）会自然盖住任务栏，等效于「全屏自动隐藏」

    背景（为什么设置里点了没用）：
      Arke 的任务栏是自绘实现，不注册为系统 AppBar，也不读取
      HKCU\...\Explorer\Advanced\TaskbarAl 与 StuckRects3，
      所以 Windows 设置里的「自动隐藏任务栏」「任务栏对齐方式」对它无效。
      唯一有效的做法就是取消它的置顶标志。

.PARAMETER InstallStartup
    安装开机自启（Run 项 + 启动文件夹 + 常驻守护），外壳/内核升级后自动恢复。

.PARAMETER Uninstall
    移除开机自启与守护进程，并把任务栏恢复为「始终置顶」。

.PARAMETER Status
    只检测并打印当前状态，不做任何修改。

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Fix-ArkeTaskbar.ps1
    执行一次修复（立即生效，不设置自启）

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Fix-ArkeTaskbar.ps1 -InstallStartup
    修复并安装开机自启守护
#>
[CmdletBinding()]
param(
    [switch]$InstallStartup,
    [switch]$Uninstall,
    [switch]$Status
)

$ErrorActionPreference = 'Stop'
$Script:Root     = Join-Path $env:ProgramData 'ArkeTaskbarFix'
$Script:GuardPs1 = Join-Path $Script:Root 'MoveTaskbarBehindFullscreen.ps1'
$Script:GuardVbs = Join-Path $Script:Root 'start.vbs'
$Script:GuardLog = Join-Path $Script:Root 'guard.log'
$Script:RunKey   = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$Script:RunName  = 'ArkeTaskbarFix'

# ---------- 原生 API ----------
if (-not ('ArkeTbFix.Native' -as [type])) {
    Add-Type -Namespace ArkeTbFix -Name Native -MemberDefinition @'
[DllImport("user32.dll", CharSet=CharSet.Auto, SetLastError=true)]
public static extern IntPtr FindWindow(string lpClassName, string lpWindowName);
[DllImport("user32.dll", SetLastError=true)]
public static extern bool EnumWindows(EnumProc lpEnumFunc, IntPtr lParam);
public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
[DllImport("user32.dll", CharSet=CharSet.Auto)]
public static extern int GetClassName(IntPtr hWnd, System.Text.StringBuilder lpClassName, int nMaxCount);
[DllImport("user32.dll")]
public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
[DllImport("user32.dll")]
public static extern bool IsWindow(IntPtr hWnd);
[DllImport("user32.dll")]
public static extern bool IsWindowVisible(IntPtr hWnd);
[DllImport("user32.dll")]
public static extern int GetWindowLong(IntPtr hWnd, int nIndex);
[DllImport("user32.dll", SetLastError=true)]
public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
'@
}

$HWND_TOPMOST    = [IntPtr](-1)
$HWND_NOTOPMOST  = [IntPtr](-2)
$SWP_NOSIZE      = 0x0001
$SWP_NOMOVE      = 0x0002
$SWP_NOACTIVATE  = 0x0010
$GWL_EXSTYLE     = -20
$WS_EX_TOPMOST   = 0x00000008

function Write-Step { param([string]$m) Write-Host "  $m" -ForegroundColor Cyan }
function Write-Ok   { param([string]$m) Write-Host "  [OK] $m" -ForegroundColor Green }
function Write-Warn2{ param([string]$m) Write-Host "  [!]  $m" -ForegroundColor Yellow }
function Write-Err2 { param([string]$m) Write-Host "  [X]  $m" -ForegroundColor Red }

function Get-TrayWnd {
    $h = [ArkeTbFix.Native]::FindWindow('Shell_TrayWnd', $null)
    if ($h -ne [IntPtr]::Zero -and [ArkeTbFix.Native]::IsWindow($h)) { return $h }
    return [IntPtr]::Zero
}

function Test-IsTopmost {
    param([IntPtr]$h)
    if ($h -eq [IntPtr]::Zero) { return $false }
    return [bool](([ArkeTbFix.Native]::GetWindowLong($h, $GWL_EXSTYLE)) -band $WS_EX_TOPMOST)
}

# 注意：本镜像的 FindWindow('Progman') 可能返回 0，必须用 EnumWindows 枚举
function Get-ShellWindowList {
    $list = New-Object System.Collections.ArrayList
    $cb = [ArkeTbFix.Native+EnumProc]{
        param($h, $l)
        $sb = New-Object System.Text.StringBuilder 256
        [void][ArkeTbFix.Native]::GetClassName($h, $sb, 256)
        $cls = $sb.ToString()
        if ($cls -eq 'Progman' -or $cls -eq 'WorkerW' -or $cls -eq 'Shell_TrayWnd') {
            $procId = 0
            [void][ArkeTbFix.Native]::GetWindowThreadProcessId($h, [ref]$procId)
            [void]$list.Add([pscustomobject]@{
                Handle  = $h
                Class   = $cls
                PID     = $procId
                Visible = [ArkeTbFix.Native]::IsWindowVisible($h)
            })
        }
        return $true
    }
    [void][ArkeTbFix.Native]::EnumWindows($cb, [IntPtr]::Zero)
    return $list
}

function Get-GuardProcess {
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine -like '*MoveTaskbarBehindFullscreen*' }
}

function Show-Status {
    Write-Host ''
    Write-Host '=== 当前状态 ===' -ForegroundColor White
    $ex = Get-Process explorer -ErrorAction SilentlyContinue
    if ($ex) {
        foreach ($p in $ex) {
            Write-Ok "explorer.exe PID=$($p.Id) 内存=$([math]::Round($p.WorkingSet64/1MB,1))MB 响应=$($p.Responding)"
        }
    } else {
        Write-Err2 'explorer.exe 未运行（桌面外壳缺失）'
    }

    $wins = Get-ShellWindowList
    foreach ($c in 'Progman', 'WorkerW', 'Shell_TrayWnd') {
        $hit = $wins | Where-Object { $_.Class -eq $c } | Select-Object -First 1
        if ($hit) {
            $extra = ''
            if ($c -eq 'Shell_TrayWnd') { $extra = "  置顶=$(if (Test-IsTopmost $hit.Handle) { '是' } else { '否' })" }
            Write-Ok "$c 存在 (句柄=$($hit.Handle) PID=$($hit.PID) 可见=$($hit.Visible)$extra)"
        } else {
            Write-Err2 "$c 不存在"
        }
    }

    $tray = Get-TrayWnd
    if ($tray -ne [IntPtr]::Zero) {
        if (Test-IsTopmost $tray) {
            Write-Warn2 '任务栏当前为「始终置顶」-> 全屏应用盖不住它，需要修复'
        } else {
            Write-Ok '任务栏为普通窗口 -> 全屏应用可以盖住它（全屏隐藏已生效）'
        }
    }

    $run = (Get-ItemProperty -Path $Script:RunKey -Name $Script:RunName -ErrorAction SilentlyContinue).$Script:RunName
    if ($run) { Write-Ok "开机自启已安装: $run" } else { Write-Warn2 '开机自启未安装' }
    $gp = Get-GuardProcess
    if ($gp) { Write-Ok "守护进程运行中: PID=$(($gp | ForEach-Object { $_.ProcessId }) -join ',')" } else { Write-Warn2 '守护进程未运行' }
    Write-Host ''
}

function Ensure-Shell {
    Write-Host ''
    Write-Host '=== 1/2 检查桌面外壳 ===' -ForegroundColor White
    $needStart = $false
    if (-not (Get-Process explorer -ErrorAction SilentlyContinue)) { $needStart = $true }
    if ((Get-TrayWnd) -eq [IntPtr]::Zero) { $needStart = $true }

    if (-not $needStart) {
        $wins = Get-ShellWindowList
        $hasProgman = [bool]($wins | Where-Object { $_.Class -eq 'Progman' })
        $hasWorker  = [bool]($wins | Where-Object { $_.Class -eq 'WorkerW' })
        Write-Ok "外壳已就绪：explorer 运行中，Shell_TrayWnd$(if ($hasProgman) { '、Progman' })$(if ($hasWorker) { '、WorkerW' }) 均在位"
        Write-Step '无需重启 explorer（重启会短暂丢失桌面和任务栏）'
        return $true
    }

    Write-Warn2 '外壳缺失，尝试拉起 explorer.exe ...'
    $exe = Join-Path $env:SystemRoot 'explorer.exe'
    for ($attempt = 1; $attempt -le 4; $attempt++) {
        Write-Step "第 $attempt 次启动 explorer.exe"
        Start-Process -FilePath $exe
        for ($i = 0; $i -lt 10; $i++) {
            Start-Sleep -Seconds 2
            if ((Get-TrayWnd) -ne [IntPtr]::Zero) {
                Start-Sleep -Seconds 3
                Write-Ok "任务栏已出现（第 $([int](($i + 1) * 2)) 秒），外壳恢复"
                return $true
            }
        }
        Write-Warn2 "第 $attempt 次未成功，清理残留实例后重试"
        Get-Process explorer -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 3
    }
    Write-Err2 '多次尝试仍未能拉起任务栏。请重启电脑后再运行本工具。'
    return $false
}

function Set-TaskbarNormalWindow {
    Write-Host ''
    Write-Host '=== 2/2 取消任务栏「始终置顶」 ===' -ForegroundColor White
    $tray = Get-TrayWnd
    if ($tray -eq [IntPtr]::Zero) { Write-Err2 '找不到 Shell_TrayWnd，跳过'; return $false }
    if (-not (Test-IsTopmost $tray)) { Write-Ok '任务栏已经是普通窗口，无需修改'; return $true }

    $ok = [ArkeTbFix.Native]::SetWindowPos($tray, $HWND_NOTOPMOST, 0, 0, 0, 0, ($SWP_NOSIZE -bor $SWP_NOMOVE -bor $SWP_NOACTIVATE))
    Start-Sleep -Milliseconds 400
    if ($ok -and -not (Test-IsTopmost $tray)) {
        Write-Ok '已取消置顶：全屏应用（浏览器 F11 等）现在会盖住任务栏'
        return $true
    }
    Write-Err2 '取消置顶失败（可能被外壳重新设回）。请运行 -InstallStartup 安装守护进程持续守护'
    return $false
}

function Install-Autostart {
    Write-Host ''
    Write-Host '=== 安装开机自启守护 ===' -ForegroundColor White
    if (-not (Test-Path $Script:Root)) { New-Item -ItemType Directory -Path $Script:Root -Force | Out-Null }

    $guard = @'
# Arke 任务栏守护：持续取消 Shell_TrayWnd 的“始终置顶”，使全屏应用能盖住任务栏
# 由 ArkeTaskbarFix 自启项启动，常驻运行
$log = Join-Path $env:ProgramData 'ArkeTaskbarFix\guard.log'
function Write-Log($m) {
    try { Add-Content -LiteralPath $log -Value ("{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m) -Encoding UTF8 } catch { }
}
Write-Log "守护启动"
Add-Type -Namespace ArkeGuard -Name Native -MemberDefinition @"
[DllImport("user32.dll", CharSet=CharSet.Auto)] public static extern IntPtr FindWindow(string c, string n);
[DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
[DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int idx);
[DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
"@
Write-Log "类型加载完成"
$HWND_NOTOPMOST = [IntPtr](-2)
$SWP = 0x0001 -bor 0x0002 -bor 0x0010
while ($true) {
    try {
        $t = [ArkeGuard.Native]::FindWindow('Shell_TrayWnd', $null)
        if ($t -ne [IntPtr]::Zero -and [ArkeGuard.Native]::IsWindow($t)) {
            if (([ArkeGuard.Native]::GetWindowLong($t, -20)) -band 0x8) {
                [void][ArkeGuard.Native]::SetWindowPos($t, $HWND_NOTOPMOST, 0, 0, 0, 0, $SWP)
                Write-Log ("已取消置顶 hwnd={0}" -f $t)
            }
        }
    } catch { Write-Log ("异常: {0}" -f $_.Exception.Message) }
    Start-Sleep -Seconds 3
}
'@
    [System.IO.File]::WriteAllText($Script:GuardPs1, $guard, (New-Object System.Text.UTF8Encoding($true)))
    Write-Ok "守护脚本: $Script:GuardPs1"

    # .vbs 必须 ASCII/ANSI，带 BOM 会报“无效字符”
    $vbs = @"
' Arke taskbar fix launcher (no window)
Set sh = CreateObject("WScript.Shell")
sh.Run "powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File ""$Script:GuardPs1""", 0, False
"@
    [System.IO.File]::WriteAllText($Script:GuardVbs, $vbs, (New-Object System.Text.ASCIIEncoding))
    Write-Ok "无窗口启动器: $Script:GuardVbs"

    New-ItemProperty -Path $Script:RunKey -Name $Script:RunName -Value "wscript.exe `"$Script:GuardVbs`"" -PropertyType String -Force | Out-Null
    Write-Ok '已写入 HKCU Run 自启项'

    $startup = [Environment]::GetFolderPath('Startup')
    Copy-Item -LiteralPath $Script:GuardVbs -Destination (Join-Path $startup 'ArkeTaskbarFix.vbs') -Force
    Write-Ok "已放入启动文件夹: $(Join-Path $startup 'ArkeTaskbarFix.vbs')"

    if (-not (Get-GuardProcess)) {
        Start-Process -FilePath 'wscript.exe' -ArgumentList "`"$Script:GuardVbs`"" -WindowStyle Hidden
        Start-Sleep -Seconds 4
    }
    $gp = Get-GuardProcess
    if ($gp) {
        Write-Ok "守护进程已运行: PID=$(($gp | ForEach-Object { $_.ProcessId }) -join ',')"
    } else {
        Write-Warn2 '守护进程未检测到，请双击 start.vbs 手动启动'
    }
}

function Uninstall-Autostart {
    Write-Host ''
    Write-Host '=== 卸载开机自启 ===' -ForegroundColor White
    Remove-ItemProperty -Path $Script:RunKey -Name $Script:RunName -ErrorAction SilentlyContinue
    Write-Ok '已删除 HKCU Run 自启项'

    $startupVbs = Join-Path ([Environment]::GetFolderPath('Startup')) 'ArkeTaskbarFix.vbs'
    if (Test-Path $startupVbs) { Remove-Item -LiteralPath $startupVbs -Force; Write-Ok '已删除启动文件夹快捷启动' }

    $gp = Get-GuardProcess
    if ($gp) {
        $gp | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        Write-Ok '已结束守护进程'
    }

    $tray = Get-TrayWnd
    if ($tray -ne [IntPtr]::Zero) {
        [void][ArkeTbFix.Native]::SetWindowPos($tray, $HWND_TOPMOST, 0, 0, 0, 0, ($SWP_NOSIZE -bor $SWP_NOMOVE -bor $SWP_NOACTIVATE))
        Write-Ok '任务栏已恢复为「始终置顶」（原厂行为）'
    }
    Write-Step "守护文件仍保留在 $Script:Root ，可手动删除"
}

# ---------- 主流程 ----------
Write-Host ''
Write-Host '============================================' -ForegroundColor White
Write-Host '  Arke 任务栏一键修复  (Arke Taskbar Fix)'   -ForegroundColor White
Write-Host '============================================' -ForegroundColor White

try {
    if ($Status) {
        Show-Status
    }
    elseif ($Uninstall) {
        Uninstall-Autostart
    }
    else {
        $shellOk = Ensure-Shell
        if ($shellOk) { [void](Set-TaskbarNormalWindow) } else { Write-Warn2 '外壳未恢复，跳过任务栏修改' }
        if ($InstallStartup) { Install-Autostart }
        Show-Status
        Write-Host '提示：把本工具加入开机启动（-InstallStartup / 一键安装自启.bat）后，' -ForegroundColor DarkGray
        Write-Host '      外壳或内核再升级时会自动重新修复。' -ForegroundColor DarkGray
        Write-Host ''
    }
}
catch {
    Write-Err2 "执行出错: $($_.Exception.Message)"
    exit 1
}
exit 0

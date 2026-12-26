# Arke 任务栏一键修复

修复把 `explorer.exe` 替换为 **Arke（S2C Rust Explorer）** 的 Windows 11 精简镜像上的两个经典问题：

1. **桌面外壳缺失** —— 开机后没有桌面图标 / 没有任务栏（`explorer.exe`、`Progman`、`WorkerW`、`Shell_TrayWnd` 丢失）
2. **全屏时任务栏不隐藏** —— 浏览器按 F11 全屏后任务栏仍压在最上层
3. **按 Win+D 整个外壳崩掉** —— 桌面、任务栏一起消失，explorer 进程直接没了（Arke 0.12.3 的 taskbar panic）

> 已在 `Windows 11 29716 (IoT S2C) + Arke 0.12.3` 实测通过。

## 下载后怎么用（三种，按需选）

| 文件 | 作用 |
|---|---|
| `一键修复.bat` | **双击即修**，立即生效，不写任何自启��适合临时救急 |
| `一键安装自启.bat` | 修复 **并** 安装开机自启守护 —— 以后 Arke / 内核再升级会自动重新修复 |
| `一键检查状态.bat` | 只看当前状态，不做修改 |
| `一键卸载.bat` | 移除自启与守护，任务栏恢复「始终置顶」 |
| `一键安装WinD守护.bat` | **修 Win+D 崩溃**：拦住 Win+D 并自己做「显示桌面」，装开机自启 |
| `一键卸载WinD守护.bat` | 移除 Win+D 守护与自启 |

只想以后升级后不用管，双击 **`一键安装自启.bat`** 即可。全程**不需要管理员权限**，不需要重启。

## 它到底做了什么

### 第一步：确保桌面外壳在

按顺序检查 `explorer.exe` 进程、`Shell_TrayWnd`、`Progman`、`WorkerW`：

- 都在 → 直接跳过（**不重启** explorer，重启会让桌面和任务栏瞬间消失再重建）
- 有缺失 → 拉起 `explorer.exe`，每 2 秒轮询一次任务栏窗口，最多重试 4 轮

> 坑：这类镜像上 `FindWindow("Progman", NULL)` 经常返回 0，必须用 `EnumWindows` 枚举窗口类名才靠得住，脚本里就是这么做的。

### 第二步：把任务栏从「始终置顶」降为普通窗口

Arke 的任务栏窗口带 `WS_EX_TOPMOST` 标志，所以永远压在一切窗口之上——全屏应用也盖不住它。

脚本调用：

```
SetWindowPos(Shell_TrayWnd, HWND_NOTOPMOST, 0,0,0,0, SWP_NOSIZE|SWP_NOMOVE|SWP_NOACTIVATE)
```

效果：

- 平时：任务栏照样固定在屏幕底部，不挡任何窗口
- 全屏时：全屏窗口在整个屏幕上绘制，自然把任务栏盖住 → **等效「全屏自动隐藏」**
- 退出全屏：任务栏立刻回到可见

实测方式：开一个 `0,0 - 2560,1600` 的窗口后对屏幕底部采样，全部变成窗口内容即为成功。

## 第三步（可选但强烈建议）：修 Win+D 一按就崩

### 症状

按 `Win+D` 想回桌面，结果桌面图标和任务栏一起消失，任务管理器里根本找不到 `explorer.exe`；有的机器上会“像进了文件管理器窗口，但没有外壳程序”。

### 根因（不是设置问题，是 Arke 的 bug）

`%LOCALAPPDATA%\Arke\arke.log` 里能直接看到：

```
ERROR panic (thread s2c-desktop-shell): panicked at crates\app\src\s2c_shell\taskbar.rs:1263:45:
RefCell already mutably borrowed
ERROR panic in a function that cannot unwind
```

`Win+D` 会走进 Arke 任务栏模块的「显示桌面」路径，那里有一处 `RefCell` 双重可变借用，panic 之后 `panic in a function that cannot unwind` 直接把**整个外壳进程带走**。任务栏窗口 `Shell_TrayWnd` 和桌面一起消失，所以看起来“没有这个程序”。

### 修法：在钩子层把 Win+D 拦下来

`win-d-guard/ArkeWinDGuard.exe`（源码 `win-d-guard/ArkeWinDGuard.cs`，10 KB，.NET Framework 自带运行库即可）做一个低层键盘钩子：

1. 检测到「Win 按住 + D」→ 直接吞掉这个 `D`（返回 1），Arke 的 `WH_KEYBOARD_LL` 兜底热键永远收不到它
2. **绝不吞 Win 的抬起事件**，改在抬起前注入一次无害的 `Ctrl` 轻点 —— 外壳看到的是「Win+Ctrl」这个真实组合键，不会因为「单独按了 Win」而弹出开始菜单，同时键状态照常复位
3. 自己用 `EnumWindows` + `ShowWindow(SW_MINIMIZE)` 做「显示桌面」，再按一次 `SW_RESTORE` 还原
4. 个别 gpui/Zed 自绘窗口拒绝最小化时，用 `SetWindowPos(SWP_HIDEWINDOW)` 隐藏兜底，还原时 `SWP_SHOWWINDOW`

> 第 2 条的写法是踩了坑才定下来的：最早版本为了压住开始菜单，把 Win 的**抬起**也吞了，结果系统一直以为 Win 还按着，之后打字全部变成 Win+字母 快捷键（按 `a` 弹操作中心之类）。现在的做法既不复位失败，也不弹开始菜单。

安装位置 `C:\ProgramData\ArkeWinDGuard\`，自启同样是双写：`HKCU\...\Run\ArkeWinDGuard` + 启动文件夹 `ArkeWinDGuard.lnk`。
日志：`C:\ProgramData\ArkeWinDGuard\guard.log`。

### 已知限制

- **提权窗口动不了**：以管理员身份运行的程序（例如本镜像自带的任务管理器 Argus）创建的窗口，普通权限的守护受 UIPI 限制无法最小化，按 Win+D 后它会留在桌面。
- 守护必须运行；被卸载或被杀掉后，Win+D 会重新触发上面的 panic。
- 只拦 `Win+D`，其它 Win 组合键（Win+E、Win+R…）行为不变。
- 如果你装过最早那版（吞 Win 抬起）并且已经出现「打字变快捷键」：**按一下 Win 键**（或注销/重启）即可把 Win 状态复位，换成新版后不会再发生。

## 为什么 Windows 设置里的开关是无效的

这不是设置坏了，是这套外壳没实现：

| Windows 设置项 | 存储位置 | 对 Arke 是否有效 |
|---|---|---|
| 任务栏自动隐藏 | `HKCU\...\Explorer\StuckRects3\Settings`（二进制第 0x08 字节 bit0） | ❌ 实测写入后任务栏直接起不来 |
| 任务栏对齐方式（居中） | `HKCU\...\Explorer\Advanced\TaskbarAl`（0=左, 1=中） | ❌ 值为 1 时任务栏依然左对齐 |
| 传统 AppBar 协议 | `SHAppBarMessage(ABM_GETSTATE / ABM_SETSTATE)` | ❌ 返回 0，完全无响应 |

原因：Arke 的任务栏是自绘实现，既没有注册成系统 AppBar，也不读上面这些值；它自己的配置文件 `%APPDATA%\Arke\settings.json` 里只有文件管理相关选项（主题、标签页、侧栏），没有任务栏配置。

所以本项目采用**唯一有效**的路径：直接操作任务栏窗口的置顶标志。

## 开机自启是怎么装的（双保险，均免管理员）

1. `HKCU\Software\Microsoft\Windows\CurrentVersion\Run` → `wscript.exe "<脚本目录>\start.vbs"`
2. 启动文件夹放一份 `ArkeTaskbarFix.vbs`

`start.vbs` 以无窗口方式拉起守护脚本 `%ProgramData%\ArkeTaskbarFix\MoveTaskbarBehindFullscreen.ps1`，该脚本每 3 秒检查一次：只要任务栏又被设成置顶（外壳重启、升级后都会），立刻再取消。

- 守护日志：`%ProgramData%\ArkeTaskbarFix\guard.log`
- 任务管理器里能看到的进程：`powershell.exe ... MoveTaskbarBehindFullscreen.ps1`

## 卸载 / 回滚

双击 `一键卸载.bat`（等价于 `Fix-ArkeTaskbar.ps1 -Uninstall`）：

- 删除 Run 自启项与启动文件夹里的 vbs
- 结束守护进程
- 把任务栏恢复为 `HWND_TOPMOST`（原厂行为）

`%ProgramData%\ArkeTaskbarFix` 目录会保留，可手动删除。

## 已知副作用

任务栏不再是「永远最上层」，因此当某个窗口正好覆盖屏幕最底部那条区域（例如被拖到屏幕下方的悬浮窗、部分无边框播放器）时，会短暂挡住任务栏，点击屏幕底部边缘即可唤出。这是换取「全屏能隐藏」的必要代价。

## 命令行用法

```powershell
# 立即修复（不设自启）
powershell -NoProfile -ExecutionPolicy Bypass -File .\Fix-ArkeTaskbar.ps1

# 修复 + 安装开机自启
powershell -NoProfile -ExecutionPolicy Bypass -File .\Fix-ArkeTaskbar.ps1 -InstallStartup

# 只查看状态
powershell -NoProfile -ExecutionPolicy Bypass -File .\Fix-ArkeTaskbar.ps1 -Status

# 卸载
powershell -NoProfile -ExecutionPolicy Bypass -File .\Fix-ArkeTaskbar.ps1 -Uninstall

# Win+D 守护：安装 / 查状态 / 卸载
powershell -NoProfile -ExecutionPolicy Bypass -File .\Fix-ArkeWinD.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\Fix-ArkeWinD.ps1 -Status
powershell -NoProfile -ExecutionPolicy Bypass -File .\Fix-ArkeWinD.ps1 -Uninstall
```

## 兼容性说明

- 仅针对「Arke 自绘任务栏」这类外壳；原生 Windows 请勿使用，原生任务栏本身会正确响应全屏检测。
- 判定依据：`Shell_TrayWnd` 的持有进程是 `explorer.exe`，但 `explorer.exe` 的 `ProductName` 是 `S2C Rust Explorer (Arke)`、无微软签名。
- 若你的系统里 `explorer.exe` 已换回微软原版，本工具的第二步不会起作用（也不需要）。

## License

MIT

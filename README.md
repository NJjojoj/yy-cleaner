# YY清理工具

Windows 下 YY 语音客户端的轻量清理工具。PowerShell 5.1 + WinForms 单脚本实现，配一个 .NET 启动壳，免安装、免依赖。

## 清理内容

- **旧版本目录**：同一安装根下保留版本号最大的那一版，其余版本目录整体删除，同时精简 `Launcher.xml` 中对应的 `VersionInfo` 节点
- **广告助手组件**：匹配当前版本目录下的 `yyad*.dll`（排除 admin / svr / main / common / core / proxy / game / update 等核心组件），删除前先备份
- **商城与视频组件缓存**：`%APPDATA%\duowan\yy\yycomstore` 下非 game / proxy / component 的子目录
- **广告横幅、下载、网页缓存与日志**：`cache\loginbanner`、`cache\download`、`cache\.cache2`、`log`

**不碰**：聊天记录、表情、头像、账号配置。

## 运行环境

- Windows 10 / 11
- Windows PowerShell 5.1（系统自带）
- 无需安装 .NET 运行时之外的其他组件，无联网行为

## 使用

1. 下载本仓库全部文件到同一目录（或直接 `git clone`）。
2. 双击 `YY清理工具.exe`；启动壳会在同目录查找 `YY清理工具.ps1` 并调用：

   ```
   powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "<同目录 ps1>"
   ```

3. 界面会列出各清理项与占用大小，勾选后执行。若 YY 正在运行，工具只结束安装在当前 YY 目录下的进程，不会影响其他程序；若进程关不掉，会提示从托盘手动退出。
4. 顶部「YY 安装路径」一行显示识别结果。如果显示「未搜索」或路径不对，点 **搜索 YY**：按「注册表 `HKCU:\SOFTWARE\duowan\yy` → 常见安装路径 → C/D 盘 `duowan\yy` 目录」的顺序查找，命中 `YY.exe` 或 `Launcher.xml` 即认定，找到后直接切换过去。

`打开YY清理工具.cmd` 是等价的备用启动器，exe 被安全软件拦截时可用。

脚本内所有路径取自脚本自身所在目录（`$Root`），整个文件夹搬家后仍可运行。

## 备份与还原

- 每轮清理新建 `备份\yyyyMMdd_HHmmss\`，被删的 dll 与 `Launcher.xml` 先拷入，并附 `还原清单.txt`（备份文件名 | 原绝对路径）
- 界面「还原备份」按清单把文件放回原位
- 备份只保留最近 10 份，超出自动清理最旧的

## 文件说明

| 文件 | 用途 |
| --- | --- |
| `YY清理工具.ps1` | 主程序，WinForms 界面与全部清理逻辑 |
| `YY清理工具.exe` | .NET 启动壳，调用同目录 ps1 |
| `打开YY清理工具.cmd` | 备用命令行启动器 |
| `图标.ico` | 窗体标题栏图标 |
| `交付说明.md` | 面向维护者的实现细节与自测命令 |

## 已知限制

- `Launcher.xml` 读写按 BOM 识别 UTF-8 / UTF-16 LE / UTF-16 BE，非标准编码的文件不会被改写
- YY 安装目录识别顺序：注册表 `HKCU:\SOFTWARE\duowan\yy` 的 InstallDir 上一级 → 常见安装路径候选 → 回落默认路径
- `YY路径.txt` 只会被读取，当前版本不会自动写入。想让工具记住自定义路径，在脚本同目录建一个 `YY路径.txt`，第一行写 YY 根目录即可
- exe 启动壳的 C# 工程源码未随仓库发布，行为与 `打开YY清理工具.cmd` 等价
- 未做冷启动与内存基线采样（一次性窗口、非常驻进程）

## 免责声明

清理类工具会删除文件。工具在删除前建备份，但请在使用前自行确认 `备份` 目录可用、重要数据另有冗余。本工具按「现状」提供，使用风险自负。

## 快速使用

双击 `YY清理工具.exe` 或 `打开YY清理工具.cmd` 打开工具，先看扫描结果再确认清理；清理前会自动备份，误删可从备份目录恢复。

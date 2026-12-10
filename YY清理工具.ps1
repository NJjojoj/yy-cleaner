param([string]$ShotPath)

# ShotPath 参数校验：确保输出目录存在且可写
if ($ShotPath) {
    try {
        $dir = [IO.Path]::GetDirectoryName($ShotPath)
        if (-not [string]::IsNullOrWhiteSpace($dir)) {
            if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
            $testFile = Join-Path $dir ([IO.Path]::GetRandomFileName())
            try {
                [IO.File]::WriteAllText($testFile, "test")
                Remove-Item -LiteralPath $testFile -Force
            } catch {
                throw "目录不可写：$dir"
            }
        }
    } catch {
        [void][System.Windows.Forms.MessageBox]::Show("截图路径无效：$ShotPath`n`n$($_.Exception.Message)", "参数错误", "OK", "Warning")
        return
    }
}

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# 高 DPI 下不发虚
try {
    if (-not ('YyTool.Dpi' -as [type])) {
        Add-Type -Name Dpi -Namespace YyTool -MemberDefinition '[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool SetProcessDPIAware();'
    }
    [void][YyTool.Dpi]::SetProcessDPIAware()
} catch {}

$Root = Split-Path -Parent $MyInvocation.MyCommand.Path

# YY 安装目录自动识别：先读注册表 InstallDir 的上一级，再试常见路径，最后才回落到老位置
function Find-YyRoot {
    $cands = New-Object System.Collections.ArrayList
    try {
        $inst = (Get-ItemProperty -LiteralPath 'HKCU:\SOFTWARE\duowan\yy' -ErrorAction Stop).InstallDir
        if ($inst) { [void]$cands.Add((Split-Path -Parent ($inst.TrimEnd('\'))) ) }
    } catch {}
    foreach ($c in @('D:\语音软件\duowan\yy', 'C:\Program Files (x86)\duowan\yy', 'C:\Program Files\duowan\yy', 'D:\Program Files (x86)\duowan\yy')) {
        [void]$cands.Add($c)
    }
    foreach ($c in $cands) { if ($c -and (Test-Path -LiteralPath (Join-Path $c 'YY.exe'))) { return $c } }
    foreach ($c in $cands) { if ($c -and (Test-Path -LiteralPath (Join-Path $c 'Launcher.xml'))) { return $c } }
    return 'D:\语音软件\duowan\yy'
}

# 更彻底的搜索：先读注册表，再扫全盘常见路径，找到 YY.exe 或 Launcher.xml 即返回
# 找到后保存到脚本目录的 YY路径.txt，下次启动自动读取
function Search-YyPath {
    $cands = New-Object System.Collections.ArrayList
    try {
        $inst = (Get-ItemProperty -LiteralPath 'HKCU:\SOFTWARE\duowan\yy' -ErrorAction Stop).InstallDir
        if ($inst) { [void]$cands.Add((Split-Path -Parent ($inst.TrimEnd('\'))) ) }
    } catch {}
    # 注册表没命中就扫全盘常见路径
    if ($cands.Count -eq 0) {
        foreach ($c in @('D:\语音软件\duowan\yy', 'C:\Program Files (x86)\duowan\yy', 'C:\Program Files\duowan\yy', 'D:\Program Files (x86)\duowan\yy')) {
            [void]$cands.Add($c)
        }
    }
    # 再扫 D 盘和 C 盘的 duowan\yy 目录（不限定父路径）
    foreach ($drive in @('D:\', 'C:\')) {
        if (Test-Path -LiteralPath $drive) {
            try {
                $dirs = @(Get-ChildItem -LiteralPath $drive -Directory -Force -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -eq 'duowan' } |
                    ForEach-Object { Join-Path $_.FullName 'yy' })
                foreach ($d in $dirs) { [void]$cands.Add($d) }
            } catch {}
        }
    }
    foreach ($c in $cands) { if ($c -and (Test-Path -LiteralPath (Join-Path $c 'YY.exe'))) { return $c } }
    foreach ($c in $cands) { if ($c -and (Test-Path -LiteralPath (Join-Path $c 'Launcher.xml'))) { return $c } }

    # 都没找到，尝试读取上次保存的路径
    $savedPath = Join-Path $Root 'YY路径.txt'
    if (Test-Path -LiteralPath $savedPath) {
        $saved = (Get-Content -LiteralPath $savedPath -ErrorAction SilentlyContinue | Select-Object -First 1).Trim()
        if ($saved -and (Test-Path -LiteralPath $saved)) { return $saved }
    }
    return $null
}

# 启动时先自动检测 YY 位置，如果上次保存过路径就用保存的
$YyRoot = Find-YyRoot
$savedPath = Join-Path $Root 'YY路径.txt'
if (Test-Path -LiteralPath $savedPath) {
    $saved = (Get-Content -LiteralPath $savedPath -ErrorAction SilentlyContinue | Select-Object -First 1).Trim()
    if ($saved -and (Test-Path -LiteralPath $saved)) { $YyRoot = $saved }
}

$DataRoot = Join-Path $env:APPDATA "duowan\yy"
$LogFile  = Join-Path $Root "操作日志.txt"
$script:state = $null

function Log($msg) {
    $line = "[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $msg
    try {
        if ((Test-Path -LiteralPath $LogFile) -and ((Get-Item -LiteralPath $LogFile).Length -gt 200KB)) {
            $keep = Get-Content -LiteralPath $LogFile -Tail 200
            [IO.File]::WriteAllLines($LogFile, [string[]]$keep, (New-Object Text.UTF8Encoding($true)))
        }
        Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8
    } catch {}
}

function SizeMB($bytes) { return [math]::Round($bytes / 1MB, 1) }

# 备份目录只保留最近 N 份，更早的整目录删掉（和「禁用更新总控台」用同一套逻辑）
function Prune-Backups($bkRoot, $Keep = 10) {
    if (-not (Test-Path -LiteralPath $bkRoot)) { return 0 }
    $dirs = @(Get-ChildItem -LiteralPath $bkRoot -Directory -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^\d{8}_\d{6}$' } |
        Sort-Object -Property Name -Descending)
    $need = $dirs.Count - $Keep
    if ($need -le 0) { return 0 }
    $deleted = 0
    for ($i = $Keep; $i -lt $dirs.Count; $i++) {
        try {
            Remove-Item -LiteralPath $dirs[$i].FullName -Recurse -Force -ErrorAction Stop
            $deleted++
        } catch {
            Log ("旧备份清理失败：" + $_.Exception.Message)
        }
    }
    return $deleted
}

function GetDirSize($path) {
    if (-not (Test-Path -LiteralPath $path)) { return 0 }
    $s = (Get-ChildItem -LiteralPath $path -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object -Sum Length).Sum
    if ($null -eq $s) { return 0 }
    return $s
}

function Get-YyState {
    $st = @{}
    $st.Versions = @()
    if (Test-Path -LiteralPath $YyRoot) {
        $st.Versions = @(Get-ChildItem -LiteralPath $YyRoot -Directory -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^\d+\.\d+\.\d+\.\d+$' } |
            ForEach-Object { @{ Name = $_.Name; Path = $_.FullName; Size = (GetDirSize $_.FullName) } })
    }
    $st.InstallSize = 0
    foreach ($v in $st.Versions) { $st.InstallSize += $v.Size }

    $keep = $null
    if ($st.Versions.Count -gt 0) {
        $keep = ($st.Versions | Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1)
    }
    $st.Keep = $keep
    $st.Old  = @()
    if ($null -ne $keep) {
        $st.Old = @($st.Versions | Where-Object { $_.Name -ne $keep.Name })
    }

    $st.AdHandle = 0
    $st.AdFiles  = @()
    # 只扫当前版本目录：旧版本是整个目录一起删的，扫进去会把同一份 dll 算两次大小
    if ($null -ne $keep) {
        $v = $keep
        # 广告组件不一定永远叫 yyadhelper.dll：按 yyad*.dll 匹配，但排除 adminsvr/common 这类核心组件
        foreach ($af in @(Get-ChildItem -LiteralPath $v.Path -File -Force -ErrorAction SilentlyContinue |
                          Where-Object { $_.Name -match '^yyad[a-z0-9_]*\.dll$' -and $_.Name -notmatch '(?i)admin|svr|main|common|core|proxy|game|update' })) {
            $st.AdFiles += $af.FullName
            $st.AdHandle += $af.Length
        }
    }

    $st.StoreSize = 0
    $st.StoreDirs = @()
    $storeRoot = Join-Path $DataRoot "yycomstore"
    if (Test-Path -LiteralPath $storeRoot) {
        foreach ($d in (Get-ChildItem -LiteralPath $storeRoot -Directory -Force -ErrorAction SilentlyContinue)) {
            # 白名单：名字里带 game / proxy / component 的是游戏与组件代理缓存，保留不动
            if ($d.Name -match '(?i)game|proxy|component') { continue }
            $sz = GetDirSize $d.FullName
            if ($sz -gt 0) {
                $st.StoreDirs += @{ Name = $d.Name; Path = $d.FullName; Size = $sz }
                $st.StoreSize += $sz
            }
        }
    }

    $st.CacheSize = 0
    foreach ($rel in @("cache\loginbanner", "cache\download", "cache\.cache2", "log")) {
        $st.CacheSize += GetDirSize (Join-Path $DataRoot $rel)
    }

    $st.Running = (@(Get-Process -Name YY, yyexternal -ErrorAction SilentlyContinue).Count -gt 0)
    # DataSize 由 StoreSize + CacheSize 覆盖，不再对整个 DataRoot 做二次递归扫描
    $st.DataSize = $st.StoreSize + $st.CacheSize
    return $st
}

function Stop-Yy {
    # 只结束安装在当前 YY 目录里的进程，别的程序一概不碰
    $cand = @(Get-Process -Name YY, yyexternal, yylauncher, svrmanager, yyrun, yyldrsvr -ErrorAction SilentlyContinue)
    $mine = @()
    foreach ($pr in $cand) {
        try { if ($pr.Path -and $pr.Path.StartsWith($YyRoot, 'OrdinalIgnoreCase')) { $mine += $pr } } catch { }
    }
    if ($mine.Count -eq 0) { return 0 }
    foreach ($pr in $mine) { try { Stop-Process -Id $pr.Id -Force -ErrorAction Stop } catch { } }
    $left = 0
    for ($i = 0; $i -lt 12; $i++) {
        Start-Sleep -Milliseconds 250
        $left = 0
        foreach ($pr in (Get-Process -Name YY, yyexternal, yylauncher, svrmanager, yyrun, yyldrsvr -ErrorAction SilentlyContinue)) {
            try { if ($pr.Path -and $pr.Path.StartsWith($YyRoot, 'OrdinalIgnoreCase')) { $left++ } } catch { }
        }
        if ($left -eq 0) { break }
    }
    return $left
}

function Get-BakDir {
    # 一轮清理只建一个备份文件夹，dll 和 Launcher.xml 都放进去
    if (-not $script:bakDir) {
        $dir = Join-Path $Root ("备份\" + (Get-Date -Format "yyyyMMdd_HHmmss"))
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $script:bakDir = $dir
    }
    return $script:bakDir
}

function Backup-AdFiles($paths) {
    # 一轮里可能有多个广告组件，备份名重复时加序号，避免互相覆盖
    $dir = Get-BakDir
    foreach ($path in $paths) {
        $base = Split-Path -Leaf $path
        $name = $base
        $i = 1
        while (Test-Path -LiteralPath (Join-Path $dir $name)) {
            $name = [IO.Path]::GetFileNameWithoutExtension($base) + "_$i.dll"
            $i++
        }
        Copy-Item -LiteralPath $path -Destination (Join-Path $dir $name) -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath (Join-Path $dir $name)) { Add-BakManifest $dir $name $path }
    }
    return $dir
}

# 往备份目录的「还原清单.txt」追加一行：备份文件名|原来的绝对路径
function Add-BakManifest($dir, $bakName, $origPath) {
    $mf = Join-Path $dir "还原清单.txt"
    $line = ($bakName + "|" + $origPath)
    $enc = New-Object Text.UTF8Encoding($false)
    if (Test-Path -LiteralPath $mf) {
        [IO.File]::AppendAllText($mf, ("`r`n" + $line), $enc)
    } else {
        [IO.File]::WriteAllText($mf, $line, $enc)
    }
}

# 按清单把备份文件放回原位置（本地模型起草，已修正为 LiteralPath、去空行、清单缺失返回 0,0）
function Restore-Bak($BakDir) {
    $ok = 0
    $bad = 0
    $mf = Join-Path $BakDir "还原清单.txt"
    if (-not (Test-Path -LiteralPath $mf)) {
        $null = Log ("还原跳过：这个备份里没有还原清单（" + $BakDir + "）")
        return @(0, 0)
    }
    foreach ($ln in (Get-Content -LiteralPath $mf -Encoding UTF8)) {
        if ($null -eq $ln) { continue }
        $ln = $ln.Trim()
        if ($ln -eq "") { continue }
        $ix = $ln.IndexOf('|')
        if ($ix -lt 1) { $bad++; continue }
        $bakName = $ln.Substring(0, $ix).Trim()
        $orig = $ln.Substring($ix + 1).Trim()
        $src = Join-Path $BakDir $bakName
        if (-not (Test-Path -LiteralPath $src)) {
            $bad++
            $null = Log ("还原跳过：备份里缺 " + $bakName)
            continue
        }
        $parent = [IO.Path]::GetDirectoryName($orig)
        if (-not (Test-Path -LiteralPath $parent)) {
            $bad++
            $null = Log ("还原跳过：目标目录不存在 " + $parent)
            continue
        }
        try {
            Copy-Item -LiteralPath $src -Destination $orig -Force -ErrorAction Stop
            $ok++
            $null = Log ("已还原 " + $orig)
        } catch {
            $bad++
            $null = Log ("还原失败 " + $orig + "：" + $_.Exception.Message)
        }
    }
    return @($ok, $bad)
}

# 找最近一份带还原清单的备份
function Get-LatestBak {
    $bkRoot = Join-Path $Root "备份"
    if (-not (Test-Path -LiteralPath $bkRoot)) { return $null }
    $dirs = @(Get-ChildItem -LiteralPath $bkRoot -Directory -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^\d{8}_\d{6}$' -and (Test-Path -LiteralPath (Join-Path $_.FullName '还原清单.txt')) } |
        Sort-Object -Property Name -Descending)
    if ($dirs.Count -eq 0) { return $null }
    return $dirs[0]
}

# 只删掉旧版本的 VersionInfo 节点，文档其余内容和原编码都不动（本地模型起草，已修正编码与 LiteralPath）
function Update-LauncherXml($Path, $KeepName) {
    try {
        $raw = [IO.File]::ReadAllBytes($Path)
        $hasBom = ($raw.Length -ge 3 -and $raw[0] -eq 0xEF -and $raw[1] -eq 0xBB -and $raw[2] -eq 0xBF)
        # 按 BOM 识别 UTF-8 / UTF-16 LE / UTF-16 BE，读入与写回用同一套编码
        if ($raw.Length -ge 2 -and $raw[0] -eq 0xFF -and $raw[1] -eq 0xFE) {
            $enc = [Text.Encoding]::Unicode
        } elseif ($raw.Length -ge 2 -and $raw[0] -eq 0xFE -and $raw[1] -eq 0xFF) {
            $enc = [Text.Encoding]::BigEndianUnicode
        } else {
            $enc = New-Object Text.UTF8Encoding($hasBom)
        }
        $text = [IO.File]::ReadAllText($Path, $enc)
        $doc = New-Object System.Xml.XmlDocument
        $doc.PreserveWhitespace = $true
        $doc.LoadXml($text)
        $found = $false
        foreach ($vi in @($doc.SelectNodes('/LauncherInfo/VersionInfo'))) {
            $no = $vi.GetAttribute('No')
            $pth = $vi.GetAttribute('yyPath')
            if ($no -eq $KeepName -or $pth -eq $KeepName) { $found = $true; continue }
            [void]$vi.ParentNode.RemoveChild($vi)
        }
        if (-not $found) {
            $li = $doc.SelectSingleNode('/LauncherInfo')
            if ($null -eq $li) {
                $li = $doc.CreateElement('LauncherInfo')
                [void]$doc.AppendChild($li)
            }
            $vi = $doc.CreateElement('VersionInfo')
            [void]$vi.SetAttribute('No', $KeepName)
            [void]$vi.SetAttribute('yyPath', $KeepName)
            [void]$vi.SetAttribute('Enable', '1')
            [void]$vi.SetAttribute('First', '0')
            [void]$vi.SetAttribute('Index', '1')
            [void]$li.AppendChild($vi)
        }
        $settings = New-Object System.Xml.XmlWriterSettings
        $settings.Indent = $true
        $settings.NewLineChars = "`r`n"
        $settings.OmitXmlDeclaration = $false
        $settings.Encoding = $enc
        $ms = New-Object System.IO.MemoryStream
        $w = [System.Xml.XmlWriter]::Create($ms, $settings)
        $doc.Save($w)
        $w.Flush(); $w.Close()
        [IO.File]::WriteAllBytes($Path, $ms.ToArray())
        $ms.Dispose()
        return $true
    } catch {
        Log ("改写 Launcher.xml 失败：" + $_.Exception.Message)
        return $false
    }
}

function Remove-Count($path, $label) {
    if (-not (Test-Path -LiteralPath $path)) { return 0 }
    # 先按路径类型取大小，避免对文件做无意义的递归扫描
    if (Test-Path -LiteralPath $path -PathType Container) {
        $sz = GetDirSize $path
    } else {
        $sz = (Get-Item -LiteralPath $path).Length
    }
    try {
        Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction Stop
        Log ("已删除 {0}（{1:N1} MB）" -f $label, (SizeMB $sz))
        return $sz
    } catch {
        Log ("删除失败 {0}：{1}" -f $label, $_.Exception.Message)
        return 0
    }
}

# ---------------- 界面 ----------------
# 单实例：防止开两个窗口同时删同一批文件
if (-not $ShotPath) {
    try {
        $script:mtx = New-Object System.Threading.Mutex($false, 'Local\YYCleanTool_v1')
        if (-not $script:mtx.WaitOne(0)) {
            [void][System.Windows.Forms.MessageBox]::Show('YY 清理工具已经开着一个了，切到那个窗口就行。', 'YY 清理工具', 'OK', 'Information')
            return
        }
    } catch {}
}

$form = New-Object System.Windows.Forms.Form
$form.Text = "YY 清理工具"
$form.ClientSize = New-Object System.Drawing.Size(800, 700)
$form.StartPosition = "CenterScreen"
$form.FormBorderStyle = "FixedSingle"
$form.MaximizeBox = $false
$form.BackColor = [System.Drawing.Color]::White
$form.Font = New-Object System.Drawing.Font("Microsoft YaHei UI", 9)
$icoPath = Join-Path $Root "图标.ico"
if (Test-Path -LiteralPath $icoPath) {
    try { $form.Icon = New-Object System.Drawing.Icon($icoPath) } catch {}
}

$head = New-Object System.Windows.Forms.Panel
$head.Bounds = New-Object System.Drawing.Rectangle(0, 0, 800, 110)
$headBmp = New-Object System.Drawing.Bitmap(800, 110)
$hg = [System.Drawing.Graphics]::FromImage($headBmp)
$rect = New-Object System.Drawing.Rectangle(0, 0, 800, 110)
$brush = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rect,
    [System.Drawing.Color]::FromArgb(37, 99, 235), [System.Drawing.Color]::FromArgb(30, 58, 138), 0)
$hg.FillRectangle($brush, $rect)
$hg.Dispose()
$brush.Dispose()
$head.BackgroundImage = $headBmp
$form.Controls.Add($head)

$title = New-Object System.Windows.Forms.Label
$title.Text = "YY 清理工具"
$title.Font = New-Object System.Drawing.Font("Microsoft YaHei UI", 20, [System.Drawing.FontStyle]::Bold)
$title.ForeColor = [System.Drawing.Color]::White
$title.BackColor = [System.Drawing.Color]::Transparent
$title.Bounds = New-Object System.Drawing.Rectangle(28, 16, 400, 40)
$head.Controls.Add($title)

$sub = New-Object System.Windows.Forms.Label
$sub.Text = "搜索 YY 安装位置 · 清理旧版本文件夹 · 移除广告组件 · 清空商城与广告缓存"
$sub.Font = New-Object System.Drawing.Font("Microsoft YaHei UI", 9.5)
$sub.ForeColor = [System.Drawing.Color]::FromArgb(219, 234, 254)
$sub.BackColor = [System.Drawing.Color]::Transparent
$sub.Bounds = New-Object System.Drawing.Rectangle(30, 62, 520, 20)
$head.Controls.Add($sub)

$ver = New-Object System.Windows.Forms.Label
$ver.Text = "v1.0 · 2026-11-14"
$ver.ForeColor = [System.Drawing.Color]::FromArgb(191, 219, 254)
$ver.BackColor = [System.Drawing.Color]::Transparent
$ver.TextAlign = "MiddleRight"
$ver.Bounds = New-Object System.Drawing.Rectangle(590, 24, 180, 20)
$head.Controls.Add($ver)

$pill = New-Object System.Windows.Forms.Label
$pill.Bounds = New-Object System.Drawing.Rectangle(30, 126, 740, 34)
$pill.BackColor = [System.Drawing.Color]::FromArgb(239, 246, 255)
$pill.ForeColor = [System.Drawing.Color]::FromArgb(30, 64, 175)
$pill.TextAlign = "MiddleLeft"
$pill.Padding = New-Object System.Windows.Forms.Padding(14, 0, 0, 0)
$pill.Text = "正在检测……"
$form.Controls.Add($pill)

$lv = New-Object System.Windows.Forms.ListView
$lv.Bounds = New-Object System.Drawing.Rectangle(30, 174, 740, 262)
$lv.View = "Details"
$lv.FullRowSelect = $true
$lv.GridLines = $false
$lv.BorderStyle = "FixedSingle"
$lv.HideSelection = $false
$lv.HeaderStyle = "Nonclickable"
$lv.BackColor = [System.Drawing.Color]::White
$lv.Font = New-Object System.Drawing.Font("Microsoft YaHei UI", 9)
[void]$lv.Columns.Add("项目", 160)
[void]$lv.Columns.Add("说明", 330)
[void]$lv.Columns.Add("大小", 90, [System.Windows.Forms.HorizontalAlignment]::Right)
[void]$lv.Columns.Add("状态", 150)
$form.Controls.Add($lv)

function MakeButton($text, $x, $y, $w, $primary) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $text
    $b.Bounds = New-Object System.Drawing.Rectangle($x, $y, $w, 42)
    $b.FlatStyle = "Flat"
    $b.FlatAppearance.BorderSize = 1
    $b.Font = New-Object System.Drawing.Font("Microsoft YaHei UI", 9.5)
    $b.Cursor = "Hand"
    if ($primary) {
        $b.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
        $b.ForeColor = [System.Drawing.Color]::White
        $b.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
        $b.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(29, 78, 216)
    } else {
        $b.BackColor = [System.Drawing.Color]::White
        $b.ForeColor = [System.Drawing.Color]::FromArgb(55, 65, 81)
        $b.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(209, 213, 219)
        $b.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(243, 244, 246)
    }
    return $b
}

$btnScan    = MakeButton "扫描检测" 30 448 90 $false
$btnSearch  = MakeButton "搜索 YY" 130 448 90 $false
$btnClean   = MakeButton "一键清理" 230 448 130 $true
$btnOpen    = MakeButton "打开 YY 目录" 370 448 100 $false
$btnBak     = MakeButton "查看备份" 480 448 90 $false
$btnRestore = MakeButton "还原备份" 580 448 90 $false
$btnClose   = MakeButton "关闭" 680 448 90 $false
$form.Controls.Add($btnScan)
$form.Controls.Add($btnSearch)
$form.Controls.Add($btnClean)
$form.Controls.Add($btnOpen)
$form.Controls.Add($btnBak)
$form.Controls.Add($btnRestore)
$form.Controls.Add($btnClose)

$logLabel = New-Object System.Windows.Forms.Label
$logLabel.Text = "运行记录"
$logLabel.ForeColor = [System.Drawing.Color]::FromArgb(107, 114, 128)
$logLabel.Bounds = New-Object System.Drawing.Rectangle(30, 502, 200, 20)
$form.Controls.Add($logLabel)

$logBox = New-Object System.Windows.Forms.TextBox
$logBox.Bounds = New-Object System.Drawing.Rectangle(30, 526, 740, 124)
$logBox.Multiline = $true
$logBox.ReadOnly = $true
$logBox.ScrollBars = "Vertical"
$logBox.BackColor = [System.Drawing.Color]::FromArgb(249, 250, 251)
$logBox.ForeColor = [System.Drawing.Color]::FromArgb(55, 65, 81)
$logBox.Font = New-Object System.Drawing.Font("Microsoft YaHei UI", 9)
$form.Controls.Add($logBox)

$foot = New-Object System.Windows.Forms.Label
$foot.Bounds = New-Object System.Drawing.Rectangle(30, 660, 740, 24)
$foot.ForeColor = [System.Drawing.Color]::FromArgb(107, 114, 128)
$foot.Text = ""
$form.Controls.Add($foot)

function AddRow($name, $desc, $size, $status, $color) {
    $item = New-Object System.Windows.Forms.ListViewItem($name)
    [void]$item.SubItems.Add($desc)
    [void]$item.SubItems.Add($size)
    [void]$item.SubItems.Add($status)
    if ($color) { $item.ForeColor = $color }
    [void]$lv.Items.Add($item)
}

function Refresh-List {
    $st = Get-YyState
    $script:state = $st
    $lv.Items.Clear()

    $keepName = "未检测到"
    if ($null -ne $st.Keep) { $keepName = $st.Keep.Name }

    $yyPathStatus = "未搜索"
    $yyPathColor = [System.Drawing.Color]::FromArgb(107, 114, 128)
    if ($YyRoot -and (Test-Path -LiteralPath $YyRoot)) {
        $yyPathStatus = $YyRoot
        $yyPathColor = [System.Drawing.Color]::FromArgb(22, 163, 74)
    }
    AddRow "YY 安装路径" $yyPathStatus "-" $yyPathStatus $yyPathColor

    if ($st.Old.Count -gt 0) {
        $names = ($st.Old | ForEach-Object { $_.Name }) -join "、"
        $oldSize = 0
        foreach ($o in $st.Old) { $oldSize += $o.Size }
        AddRow "旧版本文件夹" ("更新留下的旧版本：" + $names) ((SizeMB $oldSize).ToString() + " MB") "待清理" ([System.Drawing.Color]::FromArgb(185, 28, 28))
    } else {
        AddRow "旧版本文件夹" ("只保留当前版本 " + $keepName) "0 MB" "已清理" ([System.Drawing.Color]::FromArgb(22, 163, 74))
    }

    if ($st.AdHandle -gt 0) {
        AddRow "广告助手组件" ("广告加载器 {0} 个（会先备份再删）" -f $st.AdFiles.Count) ((SizeMB $st.AdHandle).ToString() + " MB") "待清理" ([System.Drawing.Color]::FromArgb(185, 28, 28))
    } else {
        AddRow "广告助手组件" "没有找到广告加载器" "0 MB" "已清理" ([System.Drawing.Color]::FromArgb(22, 163, 74))
    }

    if ($st.StoreSize -gt 0) {
        AddRow "商城 / 视频组件缓存" ("可清缓存 " + $st.StoreDirs.Count + " 份（语言包等缓存；游戏组件已保留，删掉的下次打开 YY 会自动重下）") ((SizeMB $st.StoreSize).ToString() + " MB") "待清理" ([System.Drawing.Color]::FromArgb(185, 28, 28))
    } else {
        AddRow "商城 / 视频组件缓存" "无缓存" "0 MB" "已清理" ([System.Drawing.Color]::FromArgb(22, 163, 74))
    }

    if ($st.CacheSize -gt 0) {
        AddRow "广告横幅与网页缓存" "登录页广告横幅、下载缓存、网页缓存、日志" ((SizeMB $st.CacheSize).ToString() + " MB") "待清理" ([System.Drawing.Color]::FromArgb(185, 28, 28))
    } else {
        AddRow "广告横幅与网页缓存" "无缓存" "0 MB" "已清理" ([System.Drawing.Color]::FromArgb(22, 163, 74))
    }

    $procStatus = "已关闭，可清理"
    $procColor = [System.Drawing.Color]::FromArgb(22, 163, 74)
    if ($st.Running) {
        $procStatus = "正在运行（点清理会自动关掉它）"
        $procColor = [System.Drawing.Color]::FromArgb(185, 28, 28)
    }
    AddRow "YY 运行状态" "点「一键清理」会自动关掉 YY 再清理" "-" $procStatus $procColor

    $oldSize = 0; foreach ($o in $st.Old) { $oldSize += $o.Size }
    $canFree = $oldSize + $st.AdHandle + $st.StoreSize + $st.CacheSize
    $pill.Text = ("当前版本 {0}    安装目录 {1:N1} MB    用户数据 {2:N1} MB    可释放 {3:N1} MB" -f $keepName, (SizeMB $st.InstallSize), (SizeMB $st.DataSize), (SizeMB $canFree))
    $foot.Text = ("检测完成：安装目录 {0:N1} MB，用户数据 {1:N1} MB。旧版本与缓存可全部清理，聊天记录、表情、头像不会被改动。" -f (SizeMB $st.InstallSize), (SizeMB $st.DataSize))
    $btnClean.Enabled = $true
}

function Do-Clean {
    $st = Get-YyState
    if ($st.Running) {
        $logBox.AppendText("检测到 YY 在运行，正在自动关闭 YY ...`r`n")
        Log "YY 在运行，自动关闭后继续清理"
        $form.Cursor = "WaitCursor"
        [System.Windows.Forms.Application]::DoEvents()
        $null = Stop-Yy
        Start-Sleep -Milliseconds 400
        $st = Get-YyState
        $form.Cursor = "Default"
        if ($st.Running) {
            [void][System.Windows.Forms.MessageBox]::Show("没能自动关掉 YY，可能还有进程在跑。请从右下角托盘图标右键退出 YY，再点一次「一键清理」。", "关不掉 YY", "OK", "Warning")
            return
        }
        $logBox.AppendText("YY 已关闭，继续清理`r`n")
    }
    $oldSize = 0; foreach ($o in $st.Old) { $oldSize += $o.Size }
    $total = $oldSize + $st.AdHandle + $st.StoreSize + $st.CacheSize
    if ($total -le 0) {
        [void][System.Windows.Forms.MessageBox]::Show("当前没有需要清理的内容，YY 已经是干净状态。", "无需清理", "OK", "Information")
        return
    }
    $msg = "将清理以下内容（合计约 {0:N1} MB）：`r`n`r`n" -f (SizeMB $total)
    if ($st.Old.Count -gt 0) { $msg += "· 旧版本文件夹：" + (($st.Old | ForEach-Object { $_.Name }) -join "、") + "`r`n" }
    if ($st.AdHandle -gt 0) { $msg += ("· 广告加载器 {0} 个（会先备份）`r`n" -f $st.AdFiles.Count) }
    if ($st.StoreSize -gt 0) { $msg += "· 商城/视频组件缓存 {0} 份`r`n" -f $st.StoreDirs.Count }
    if ($st.CacheSize -gt 0) { $msg += "· 广告横幅、下载、网页缓存与日志`r`n" }
    $msg += "`r`n聊天记录、表情、头像不会被删除。是否继续？"
    $r = [System.Windows.Forms.MessageBox]::Show($msg, "确认清理", "YesNo", "Question")
    if ($r -ne "Yes") { return }

    $btnScan.Enabled = $false
    $btnClean.Enabled = $false
    $form.Cursor = "WaitCursor"
    $logBox.AppendText("---- 开始清理 ----`r`n")
    Log "---- 开始清理 ----"

    $freed = 0

    if ($st.Old.Count -gt 0) {
        foreach ($o in $st.Old) { $freed += (Remove-Count $o.Path ("旧版本目录 " + $o.Name)) }
        $lxml = Join-Path $YyRoot "Launcher.xml"
        if ((Test-Path -LiteralPath $lxml) -and ($null -ne $st.Keep)) {
            $bkDir = Get-BakDir
            Copy-Item -LiteralPath $lxml -Destination (Join-Path $bkDir "Launcher.xml.bak") -Force -ErrorAction SilentlyContinue
            if (Test-Path -LiteralPath (Join-Path $bkDir "Launcher.xml.bak")) { Add-BakManifest $bkDir "Launcher.xml.bak" $lxml }
            if (Update-LauncherXml $lxml $st.Keep.Name) {
                Log ("已更新 Launcher.xml，只保留 {0}" -f $st.Keep.Name)
            }
        }
    }

    if ($st.AdHandle -gt 0) {
        $bak = Backup-AdFiles $st.AdFiles
        Log ("广告组件已备份到 " + $bak)
        foreach ($af in $st.AdFiles) { $freed += (Remove-Count $af ("广告组件 " + (Split-Path -Leaf $af))) }
    }

    foreach ($d in $st.StoreDirs) { $freed += (Remove-Count $d.Path ("商城组件缓存 " + $d.Name)) }
    foreach ($rel in @("cache\loginbanner", "cache\download", "cache\.cache2", "log")) {
        $p = Join-Path $DataRoot $rel
        if (Test-Path -LiteralPath $p) { $freed += (Remove-Count $p ("缓存 " + $rel)) }
    }

    $script:bakDir = $null
    [void](Prune-Backups (Join-Path $Root "备份") 10)

    $form.Cursor = "Default"
    $btnScan.Enabled = $true
    Log ("清理完成，共释放 {0:N1} MB" -f (SizeMB $freed))
    $logBox.AppendText(("清理完成，共释放 {0:N1} MB`r`n" -f (SizeMB $freed)))
    $tail = "建议打开一次 YY，确认语音、聊天正常。"
    if ($freed -le 0 -and $total -gt 0) {
        $tail = "一项都没删掉，多半是文件夹权限问题：关掉窗口，右键启动器选「以管理员身份运行」再试一次。"
        $logBox.AppendText("提示：有项目删除失败，可能需要在管理员权限下运行。`r`n")
    }
    Refresh-List
    [void][System.Windows.Forms.MessageBox]::Show(("清理完成，共释放 {0:N1} MB。`r`n`r`n{1}" -f (SizeMB $freed), $tail), "完成", "OK", "Information")
}

$btnScan.Add_Click({
    $btnScan.Enabled = $false
    $form.Cursor = "WaitCursor"
    try {
        Refresh-List
    } catch {
        $logBox.AppendText("扫描出错：" + $_.Exception.Message + "`r`n")
        Log ("扫描出错：" + $_.Exception.Message)
    } finally {
        $form.Cursor = "Default"
        $btnScan.Enabled = $true
    }
})

$btnSearch.Add_Click({
    $btnSearch.Enabled = $false
    $form.Cursor = "WaitCursor"
    try {
        $found = Search-YyPath
        if ($null -ne $found) {
            $YyRoot = $found
            Log ("已保存 YY 路径：" + $found)
            Refresh-List
            $logBox.AppendText("已找到 YY：`r`n" + $found + "`r`n")
            $btnClean.Enabled = $true
            [void][System.Windows.Forms.MessageBox]::Show("已找到 YY 安装位置：`r`n" + $found + "`r`n`r`n后续点「一键清理」即可直接清理。", "搜索完成", "OK", "Information")
        } else {
            $logBox.AppendText("没找到 YY，请确认已安装 YY。`r`n")
            [void][System.Windows.Forms.MessageBox]::Show("没找到 YY 安装位置。请确认 YY 已安装，或手动打开 YY 目录后重试。", "未找到", "OK", "Warning")
        }
    } catch {
        $logBox.AppendText("搜索出错：" + $_.Exception.Message + "`r`n")
        Log ("搜索出错：" + $_.Exception.Message)
    } finally {
        $form.Cursor = "Default"
        $btnSearch.Enabled = $true
    }
})

$btnClean.Add_Click({
    try {
        Do-Clean
    } catch {
        $logBox.AppendText("清理出错：" + $_.Exception.Message + "`r`n")
        Log ("清理出错：" + $_.Exception.Message)
        $form.Cursor = "Default"
        $btnScan.Enabled = $true
        $btnClean.Enabled = $true
    }
})

$btnOpen.Add_Click({
    if (Test-Path -LiteralPath $YyRoot) { Start-Process -FilePath "explorer.exe" -ArgumentList $YyRoot }
})

$btnBak.Add_Click({
    $b = Join-Path $Root "备份"
    if (-not (Test-Path -LiteralPath $b)) { New-Item -ItemType Directory -Path $b | Out-Null }
    Start-Process -FilePath "explorer.exe" -ArgumentList $b
})

$btnRestore.Add_Click({
    try {
        $bk = Get-LatestBak
        if ($null -eq $bk) {
            [void][System.Windows.Forms.MessageBox]::Show("还没有可还原的备份。先做一次「一键清理」，工具会自动把删掉的东西备份起来。", "没有备份", "OK", "Information")
            return
        }
        $st = Get-YyState
        if ($st.Running) {
            $logBox.AppendText("检测到 YY 在运行，正在自动关闭 YY ...`r`n")
            Log "还原前自动关闭 YY"
            $null = Stop-Yy
            Start-Sleep -Milliseconds 400
            $st = Get-YyState
            if ($st.Running) {
                [void][System.Windows.Forms.MessageBox]::Show("没能自动关掉 YY，请从托盘退出后再还原。", "关不掉 YY", "OK", "Warning")
                return
            }
        }
        $files = @(Get-Content -LiteralPath (Join-Path $bk.FullName "还原清单.txt") -Encoding UTF8 | Where-Object { $_.Trim() -ne "" })
        $when = $bk.Name
        $whenTxt = $when.Substring(0, 4) + "-" + $when.Substring(4, 2) + "-" + $when.Substring(6, 2) + " " +
                   $when.Substring(9, 2) + ":" + $when.Substring(11, 2) + ":" + $when.Substring(13, 2)
        $msg = ("将还原最近一次备份（{0}），共 {1} 个文件：`r`n`r`n" -f $whenTxt, $files.Count)
        foreach ($f in $files) { $msg += ("· " + ($f -split '\|')[1] + "`r`n") }
        $msg += "`r`n会覆盖当前位置的同名文件。还原后建议打开一次 YY 确认正常。是否继续？"
        $r = [System.Windows.Forms.MessageBox]::Show($msg, "确认还原", "YesNo", "Question")
        if ($r -ne "Yes") { return }
        $res = Restore-Bak $bk.FullName
        $ok = $res[0]
        $bad = $res[1]
        $logBox.AppendText(("还原完成：成功 {0} 个，跳过 {1} 个`r`n" -f $ok, $bad))
        Refresh-List
        $tail = "建议打开一次 YY 确认语音、聊天正常。"
        if ($ok -eq 0) { $tail = "一个都没放回去。多半是 YY 安装目录权限问题，试试用管理员身份运行本工具。" }
        [void][System.Windows.Forms.MessageBox]::Show(("还原完成：成功 {0} 个，跳过 {1} 个。`r`n`r`n{2}" -f $ok, $bad, $tail), "还原结果", "OK", "Information")
    } catch {
        $logBox.AppendText("还原出错：" + $_.Exception.Message + "`r`n")
        Log ("还原出错：" + $_.Exception.Message)
    }
})

$btnClose.Add_Click({ $form.Close() })

$form.Add_Shown({
    try {
        Refresh-List
    } catch {
        $logBox.AppendText("检测出错：" + $_.Exception.Message + "`r`n")
        Log ("检测出错：" + $_.Exception.Message)
    }
})

if ($ShotPath) {
    $form.Show()
    [System.Windows.Forms.Application]::DoEvents()
    Start-Sleep -Milliseconds 1200
    $bmp = New-Object System.Drawing.Bitmap($form.Width, $form.Height)
    $form.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
    $bmp.Save($ShotPath, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    $form.Close()
    Log ("已生成界面预览 " + $ShotPath)
    return
}

Log "程序启动"
[void]$form.ShowDialog()

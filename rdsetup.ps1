# rdsetup.ps1 — RustDesk 自建服务器一键安装（免输入版：zip 已随包附带，无需联网下载）
# 由「一键安装.bat」调用，或直接在管理员 PowerShell 执行
$ErrorActionPreference = "Stop"
chcp 65001 | Out-Null

function Write-Step($msg) { Write-Host ""; Write-Host "=== $msg ===" -ForegroundColor Cyan }

# ---------- 0. 管理员检查 ----------
$cur = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not (New-Object Security.Principal.WindowsPrincipal($cur)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "错误：需要管理员权限。请双击「一键安装.bat」而不是直接运行本脚本。" -ForegroundColor Red
    return
}

$dir = "C:\rustdesk-server"
# 优先使用脚本同目录下附带的 zip（免下载）；没有才联网下载兜底
$zip = Join-Path $PSScriptRoot "rustdesk-server.zip"
if (-not (Test-Path $zip) -or (Get-Item $zip).Length -lt 11000000) { $zip = "$env:TEMP\rustdesk-server.zip" }

# ---------- 1. 准备 zip ----------
Write-Step "1/8 准备 rustdesk-server 程序包"
if ((Test-Path $zip) -and (Get-Item $zip).Length -gt 11000000) {
    Write-Host "  使用随包附带的 zip（免下载）: $zip"
} else {
    Write-Host "  本地无 zip，尝试联网下载（已内置 GitHub 直连 IP 修正）..."
    $zipUrl = "https://github.com/rustdesk/rustdesk-server/releases/download/1.1.16/rustdesk-server-windows-x86_64-unsigned.zip"
    $ok = $false
    foreach ($i in 1..4) {
        try {
            curl.exe -sL --max-time 240 -o $zip --resolve "github.com:443:140.82.114.3" $zipUrl
            if ((Test-Path $zip) -and (Get-Item $zip).Length -gt 11000000) { $ok = $true; break }
        } catch {}
        Write-Host "  第 $i 次下载失败，重试..."
        Start-Sleep 3
    }
    if (-not $ok) { Write-Host "下载失败。建议用U盘/微信把完整部署包拷过来再跑。" -ForegroundColor Red; return }
}
Write-Host "  zip 就绪: $((Get-Item $zip).Length) bytes"

# ---------- 2. 解压 ----------
Write-Step "2/8 解压到 $dir"
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$ex = "$env:TEMP\rdsrv-extract"
Remove-Item $ex -Recurse -Force -ErrorAction SilentlyContinue
Expand-Archive $zip $ex -Force
Copy-Item "$ex\x86_64\hbbs.exe" "$dir\hbbs.exe" -Force
Copy-Item "$ex\x86_64\hbbr.exe" "$dir\hbbr.exe" -Force
Copy-Item "$ex\x86_64\rustdesk-utils.exe" "$dir\rustdesk-utils.exe" -Force -ErrorAction SilentlyContinue
Write-Host "  已就位: hbbs.exe / hbbr.exe"

# ---------- 3. 防火墙 ----------
Write-Step "3/8 配置防火墙放行"
$rules = @(
    @{Name="RustDesk-hbbs-TCP"; Proto="TCP"; Ports="21115,21116,21118"},
    @{Name="RustDesk-hbbr-TCP"; Proto="TCP"; Ports="21117,21119"},
    @{Name="RustDesk-hbbs-UDP"; Proto="UDP"; Ports="21116"}
)
foreach ($r in $rules) {
    Remove-NetFirewallRule -Name $r.Name -ErrorAction SilentlyContinue
    New-NetFirewallRule -Name $r.Name -DisplayName $r.Name -Direction Inbound -Action Allow -Protocol $r.Proto -LocalPort $r.Ports | Out-Null
    Write-Host "  $($r.Name): $($r.Proto) $($r.Ports)"
}

# ---------- 4. 开机自启（计划任务，SYSTEM 后台无窗口，崩溃自动重启） ----------
Write-Step "4/8 注册开机自启任务"
foreach ($t in @(@{N="RustDesk-hbbs"; E="hbbs.exe"}, @{N="RustDesk-hbbr"; E="hbbr.exe"})) {
    Unregister-ScheduledTask -TaskName $t.N -Confirm:$false -ErrorAction SilentlyContinue
    Stop-Process -Name ($t.E -replace "\.exe","") -Force -ErrorAction SilentlyContinue
    $act = New-ScheduledTaskAction -Execute "$dir\$($t.E)" -WorkingDirectory $dir
    $trg = New-ScheduledTaskTrigger -AtStartup
    $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit ([TimeSpan]::Zero)
    $pri = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
    Register-ScheduledTask -TaskName $t.N -Action $act -Trigger $trg -Settings $set -Principal $pri | Out-Null
    Start-ScheduledTask -TaskName $t.N
    Write-Host "  $($t.N) 已注册并启动"
}

# ---------- 5. 等待密钥生成 ----------
Write-Step "5/8 生成并读取服务器公钥"
$pubFile = "$dir\id_ed25519.pub"
$key = $null
foreach ($i in 1..20) {
    Start-Sleep 1
    if ((Test-Path $pubFile) -and (Get-Content $pubFile -Raw).Trim()) { $key = (Get-Content $pubFile -Raw).Trim(); break }
}
if (-not $key) { Write-Host "密钥未生成，hbbs 可能没启动。请检查任务管理器。" -ForegroundColor Red; return }
Write-Host "  公钥: $key"

# ---------- 6. 配置台式机自己的 RustDesk 客户端指向本机服务器 ----------
Write-Step "6/8 配置本机 RustDesk 客户端"
$rdCfgDir = "$env:APPDATA\RustDesk\config"
$rdCfg = "$rdCfgDir\RustDesk2.toml"
New-Item -ItemType Directory -Force -Path $rdCfgDir | Out-Null
$lines = @()
if (Test-Path $rdCfg) { $lines = Get-Content $rdCfg }
$lines = $lines | Where-Object { $_ -notmatch "^\s*(custom-rendezvous-server|relay-server|api-server|key)\s*=" }
if (($lines | Where-Object { $_ -match "^\s*\[options\]" }).Count -eq 0) { $lines = @("[options]") + $lines }
$out = @()
foreach ($l in $lines) {
    $out += $l
    if ($l -match "^\s*\[options\]") {
        $out += "custom-rendezvous-server = '127.0.0.1'"
        $out += "relay-server = '127.0.0.1'"
        $out += "key = '$key'"
    }
}
$out | Out-File -Encoding utf8 $rdCfg -Force
Write-Host "  已写入 $rdCfg（服务器 127.0.0.1）"

# ---------- 7. 重启 RustDesk 客户端使其生效 ----------
Write-Step "7/8 重启 RustDesk 客户端"
Get-Process rustdesk -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep 2
Restart-Service RustDesk -Force -ErrorAction SilentlyContinue
Start-Sleep 2
Start-Process "C:\Program Files\RustDesk\RustDesk.exe" -ErrorAction SilentlyContinue
Write-Host "  已重启"

# ---------- 8. 自检与汇总 ----------
Write-Step "8/8 自检"
Start-Sleep 3
$listen = netstat -ano | Select-String "2111[567]"
Write-Host "端口监听情况："
$listen | ForEach-Object { Write-Host ("  " + $_.Line.Trim()) }
$pubip = ""
foreach ($u in @("https://ipinfo.io/ip", "https://api.ipify.org", "https://ifconfig.me/ip")) {
    try { $pubip = (curl.exe -s --max-time 8 $u).Trim(); if ($pubip -match "^\d+\.\d+\.\d+\.\d+$") { break } } catch {}
}
$lanip = (Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -like '192.168.1.*' } | Select-Object -First 1).IPAddress
Write-Host ""
Write-Host "================ 安装完成汇总（请把这段发回给我）================" -ForegroundColor Green
Write-Host "SERVER_KEY: $key"
Write-Host "PUBLIC_IPV4: $pubip"
Write-Host "LAN_IP: $lanip"
Write-Host "TASKS: $((Get-ScheduledTask -TaskName 'RustDesk-hb*' | ForEach-Object { $_.TaskName + '=' + $_.State }) -join ', ')"
Write-Host "===============================================================" -ForegroundColor Green

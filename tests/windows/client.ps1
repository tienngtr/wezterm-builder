# client.ps1 -Assets <dir> -Distro <WSL distribution>
# Windows client test (GitHub-hosted Windows runner, PowerShell 7):
#  1. the portable zip unpacks and runs without installation; versions match;
#     only Windows' own DLLs are needed (checked at build time)
#  2. an Ubuntu 24.04 SSH server without WezTerm runs in WSL (tests/windows/server.sh)
#  3. the GUI connects through an SSH domain from wezterm_remote.lua: the server
#     installs the matching WezTerm by itself, the GUI opens a remote pane and
#     input typed through the GUI reaches the remote shell
#  4. the GUI exits: the remote mux server and shell persist
#  5. a second GUI connect re-attaches the same pane without reinstalling
#  6. files written on Windows are limited to the folder, %USERPROFILE%\.local\share\wezterm
#     and %LOCALAPPDATA%\wezterm, and deleting those (README.txt) works
param(
  [Parameter(Mandatory)] [string] $Assets,
  [string] $Distro = 'Ubuntu-24.04',
  # Renderer for the GPU-less runner: 'angle' (EGL via the bundled ANGLE on Direct3D 11/WARP)
  # or 'webgpu' (Direct3D 12 fallback adapter). Windows' own OpenGL is 1.1 there.
  [ValidateSet('angle', 'webgpu')] [string] $Render = 'angle'
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

function Pass($m) { Write-Host "PASS: $m" }
function Fail($m) { Write-Host "FAIL: $m"; Dump; exit 1 }
function Dump {
  foreach ($f in @($script:GuiErr) + @(Get-ChildItem "$HOME\.local\share\wezterm\*log*" -ErrorAction SilentlyContinue | ForEach-Object FullName)) {
    if ($f -and (Test-Path $f)) { Write-Host "----- $f"; Get-Content $f -Tail 60 | Write-Host }
  }
}
function WaitUntil([int] $Seconds, [scriptblock] $Cond) {
  $end = (Get-Date).AddSeconds($Seconds)
  while ((Get-Date) -lt $end) { if (& $Cond) { return $true }; Start-Sleep -Seconds 1 }
  return $false
}
function WslPath([string] $p) { (wsl.exe -d $Distro -u root -e wslpath -a $p | Out-String).Trim() }
$here = $PSScriptRoot
$srvSh = WslPath (Join-Path $here 'srv.sh')
# (-e: no shell in between; arguments must not contain spaces)
function Srv { wsl.exe -d $Distro -u root -e bash $srvSh @args }

$Assets = (Resolve-Path $Assets).Path
$info = Get-Content (Join-Path $Assets 'buildinfo-windows.json') | ConvertFrom-Json
$expected = $info.upstream_version
$zip = Get-ChildItem $Assets -Filter 'wezterm-pinned-*-windows-x86_64.zip' | Select-Object -First 1
if (-not $zip) { Fail 'no Windows zip in assets' }

# ------------------------------------------------------------------ 1. unpack
$base = Join-Path $env:RUNNER_TEMP 'portable'
Remove-Item $base -Recurse -Force -ErrorAction SilentlyContinue
Expand-Archive $zip.FullName $base
$dir = (Get-ChildItem $base -Directory | Select-Object -First 1).FullName
foreach ($f in 'wezterm.exe', 'wezterm-gui.exe', 'wezterm-mux-server.exe', 'strip-ansi-escapes.exe', 'conpty.dll',
               'OpenConsole.exe', 'libEGL.dll', 'libGLESv2.dll', 'mesa\opengl32.dll', 'wezterm_remote.lua',
               'wezterm.lua.example', 'README.txt', 'BUILDINFO.json', 'LICENSE.md') {
  if (-not (Test-Path (Join-Path $dir $f))) { Fail "missing $f in the zip" }
}
$wez = Join-Path $dir 'wezterm.exe'
foreach ($exe in 'wezterm', 'wezterm-mux-server') {
  $v = (& (Join-Path $dir "$exe.exe") --version | Out-String).Trim()
  if ($v -ne "$exe $expected") { Fail "$exe.exe --version: '$v' (expected '$exe $expected')" }
}
Pass "portable zip unpacked, binaries report wezterm $expected"
$zipFiles = Get-ChildItem $dir -Recurse -File | ForEach-Object { $_.FullName.Substring($dir.Length) } | Sort-Object

# ------------------------------------------------------------------ 2. server
$shared = Join-Path $env:RUNNER_TEMP 'shared'
New-Item -ItemType Directory -Force $shared | Out-Null
$serverLog = Join-Path $env:RUNNER_TEMP 'server.log'
$server = Start-Process wsl.exe -PassThru -NoNewWindow -RedirectStandardOutput $serverLog -RedirectStandardError "$serverLog.err" `
  -ArgumentList @('-d', $Distro, '-u', 'root', '-e', 'bash', (WslPath (Join-Path $here 'server.sh')), (WslPath $Assets), (WslPath $shared))
$ok = WaitUntil 120 { (Test-Path "$shared\server-ready") -or (Test-Path "$shared\server-failed") -or $server.HasExited }
Get-Content $serverLog, "$serverLog.err" -ErrorAction SilentlyContinue | Write-Host
if (-not (Test-Path "$shared\server-ready")) { Fail 'WSL server did not start' }
Pass 'Ubuntu 24.04 SSH server (no WezTerm) running in WSL'

# Client-side SSH setup: key and known host keys for WezTerm's built-in SSH client.
New-Item -ItemType Directory -Force "$HOME\.ssh" | Out-Null
Copy-Item "$shared\id_ed25519" "$HOME\.ssh\id_ed25519" -Force
Copy-Item "$shared\known_hosts" "$HOME\.ssh\known_hosts" -Force

# Snapshot of the user profile before WezTerm runs (top level of each root).
$roots = [ordered]@{ USERPROFILE = $HOME; LOCALAPPDATA = $env:LOCALAPPDATA; APPDATA = $env:APPDATA }
$before = @{}
foreach ($k in $roots.Keys) { $before[$k] = @(Get-ChildItem -Force -Name $roots[$k]) }
$localShareBefore = @(Get-ChildItem -Force -Name "$HOME\.local\share" -ErrorAction SilentlyContinue)

# Portable config next to wezterm.exe, as documented in wezterm.lua.example.
@'
local wezterm = require 'wezterm'
local remote = dofile(wezterm.executable_dir .. '/wezterm_remote.lua')
local config = wezterm.config_builder()
config.check_for_updates = false
RENDER
config.ssh_domains = {
  remote.ssh_domain('srv', { remote_address = '127.0.0.1:2222', username = 'tester',
                             assets = 'http://127.0.0.1:8000' }),
}
return config
'@ -replace 'RENDER', $(if ($Render -eq 'angle') { "config.prefer_egl = true" } else { "config.front_end = 'WebGpu'`nconfig.webgpu_force_fallback_adapter = true" }) |
  Set-Content -Encoding utf8NoBOM (Join-Path $dir 'wezterm.lua')
Write-Host "renderer: $Render"
Get-Content (Join-Path $dir 'wezterm.lua') | Write-Host

# ------------------------------------------------------------------ 3. GUI
$env:WEZTERM_LOG = 'info'
$script:GuiErr = $null
$n = 0
function Start-Gui {
  $script:n++
  $script:GuiErr = Join-Path $env:RUNNER_TEMP "gui-$($script:n).err"
  Start-Process (Join-Path $dir 'wezterm-gui.exe') -PassThru -ArgumentList @('connect', 'srv') `
    -RedirectStandardError $script:GuiErr -RedirectStandardOutput "$($script:GuiErr).out"
}
function GuiSock($gui) {
  $s = "$HOME\.local\share\wezterm\gui-sock-$($gui.Id)"
  if (Test-Path $s) { return $s } else { return $null }
}
function GuiCli($sock) { $env:WEZTERM_UNIX_SOCKET = $sock; try { & $wez cli --no-auto-start @args } finally { Remove-Item Env:WEZTERM_UNIX_SOCKET } }
function GuiPanes($sock) {
  try { $j = GuiCli $sock list --format json 2>$null | Out-String; if ($j.Trim()) { return @($j | ConvertFrom-Json) } } catch { }
  return @()
}
function GuiPaneWith($sock, $mark) {
  foreach ($p in @(GuiPanes $sock)) {
    if ($p -and ((GuiCli $sock get-text --pane-id $p.pane_id 2>$null | Out-String) -match [regex]::Escape($mark))) { return $p.pane_id }
  }
  return $null
}
$nl = [string][char]10

$gui = Start-Gui
$sock = $null; $panes = @()
# Done when the server has a pane (installed + mux server running) and the GUI shows panes.
$ok = WaitUntil 240 {
  if ($gui.HasExited) { return $true }
  $script:sock = GuiSock $gui
  if (-not $script:sock) { return $false }
  $script:panes = @(GuiPanes $script:sock | Where-Object { $_ } | ForEach-Object { $_.pane_id })
  if ($script:panes.Count -lt 1) { return $false }
  $c = (Srv panes 2>$null | Out-String).Trim()
  return ($c -match '^\d+$' -and [int]$c -ge 1)
}
if ($gui.HasExited -or $panes.Count -lt 1) { Fail "GUI did not open a remote pane (exited: $($gui.HasExited))" }
$versions = @(Srv versions)
if ($versions.Count -ne 1 -or $versions[0] -notlike "$($info.package_version -replace '-\d+$','')-*-ubuntu24.04") {
  Fail "server install: '$($versions -join ', ')'"
}
$sv = (Srv version | Out-String).Trim()
if ($sv -ne "wezterm $expected") { Fail "server wezterm: '$sv'" }
Pass "first connect installed $($versions[0]) on the server (downloaded by the server)"

Write-Host "GUI panes: $($panes -join ', ')"
foreach ($p in $panes) { GuiCli $sock send-text --pane-id $p --no-paste ('echo VIA_WIN_GUI_1 PID=$$' + $nl) }
if (-not (WaitUntil 30 { $null = Srv has-text 'VIA_WIN_GUI_1'; $LASTEXITCODE -eq 0 })) { Fail 'input typed via the GUI did not reach the remote shell' }
if (-not (WaitUntil 30 { $null -ne (GuiPaneWith $sock 'VIA_WIN_GUI_1 PID=') })) { Fail 'GUI does not show the remote output' }
Pass 'GUI drove a remote pane over the SSH domain (input and output)'

# ------------------------------------------------------------------ 4. disconnect
Stop-Process -Id $gui.Id -Force; $gui.WaitForExit(); Start-Sleep -Seconds 3
if (-not (Srv mux)) { Fail 'remote mux server not running after the GUI exited' }
$null = Srv has-text 'VIA_WIN_GUI_1'; if ($LASTEXITCODE -ne 0) { Fail 'remote session lost after the GUI exited' }
Pass 'remote mux server and session persist after the GUI exited'

# ------------------------------------------------------------------ 5. reconnect
$gui = Start-Gui
$found = $null
$ok = WaitUntil 120 {
  if ($gui.HasExited) { return $true }
  $script:sock = GuiSock $gui
  if (-not $script:sock) { return $false }
  $script:found = GuiPaneWith $script:sock 'VIA_WIN_GUI_1 PID='
  return $null -ne $script:found
}
if ($null -eq $found) { Fail 'second connect did not re-attach the existing pane' }
GuiCli $sock send-text --pane-id $found --no-paste ('echo VIA_WIN_GUI_2' + $nl)
if (-not (WaitUntil 30 { $null = Srv has-text 'VIA_WIN_GUI_2'; $LASTEXITCODE -eq 0 })) { Fail 'input after reconnect did not reach the remote shell' }
if (@(Srv versions).Count -ne 1) { Fail 'second connect changed the server install' }
Pass 'second connect re-attached the same remote pane without reinstalling'
Stop-Process -Id $gui.Id -Force; $gui.WaitForExit(); Start-Sleep -Seconds 2

# ------------------------------------------------------------------ 6. footprint
$allowed = @{ USERPROFILE = @('.local'); LOCALAPPDATA = @('wezterm'); APPDATA = @() }
$unexpected = @()
foreach ($k in $roots.Keys) {
  $new = @(Get-ChildItem -Force -Name $roots[$k] | Where-Object { $before[$k] -notcontains $_ })
  Write-Host "new in %$k%: $($new -join ', ')"
  $unexpected += $new | Where-Object { $allowed[$k] -notcontains $_ } | ForEach-Object { "%$k%\$_" }
}
$newShare = @(Get-ChildItem -Force -Name "$HOME\.local\share" -ErrorAction SilentlyContinue | Where-Object { $localShareBefore -notcontains $_ })
$unexpected += $newShare | Where-Object { $_ -ne 'wezterm' } | ForEach-Object { "%USERPROFILE%\.local\share\$_" }
$nowFiles = Get-ChildItem $dir -Recurse -File | ForEach-Object { $_.FullName.Substring($dir.Length) } | Sort-Object
$unexpected += Compare-Object $zipFiles $nowFiles | Where-Object { $_.InputObject -ne '\wezterm.lua' } | ForEach-Object { "folder: $($_.SideIndicator) $($_.InputObject)" }
if ($unexpected) { Fail "unexpected files: $($unexpected -join '; ')" }
Remove-Item "$HOME\.local\share\wezterm", "$env:LOCALAPPDATA\wezterm" -Recurse -Force -ErrorAction SilentlyContinue
if ((Test-Path "$HOME\.local\share\wezterm") -or (Test-Path "$env:LOCALAPPDATA\wezterm")) { Fail 'could not delete WezTerm runtime/cache directories' }
Pass 'files written outside the folder: only %USERPROFILE%\.local\share\wezterm and %LOCALAPPDATA%\wezterm (deleted cleanly)'

$home2 = @(Srv home)
$homeBefore = @(Get-Content "$shared\server-home-before")
$srvNew = @($home2 | Where-Object { $homeBefore -notcontains $_ })
Write-Host "new on the server: $($srvNew -join ', ')"
Srv stop | Out-Null
Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue
Write-Host 'ALL PASSED'

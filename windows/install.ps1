# Set up a Windows machine from this dotfiles, the counterpart of the Macs'
# install.sh scripts. Run it in PowerShell 7 from the clone:
#
#   pwsh -File ~\.dotfiles\windows\install.ps1 [-Theme <name>] [-Dry]
#
#   -Theme  the machine's theme, written to ~/.ssh/host-theme: one of
#           terminal/herdr-app/themes/*.json (manjuu, mocha, shiba, ...). Each
#           machine has its own, so a window always says where it is. Later
#           runs keep the one there; with none yet, every step but the theme's
#           is done.
#   -Dry    say what would be done, change nothing
#
# What it does, each step safe to run again:
#   - ~/.ssh/host-theme, and ~/.ssh/themes from ssh-themes.example if missing;
#   - $PROFILE dot-sources terminal/powershell/profile.ps1 (the old profile is
#     kept as <name>.before-dotfiles);
#   - the Herdr app's keys, mods and themes copied in (terminal/herdr-app/
#     sync.ps1), its layout when it has none, that layout shown, and its
#     theme set to the machine's;
#   - Claude Code's status line (shell/_tools/claude/statusline.ps1), which
#     feeds the usage mod;
#   - the Meslo Nerd Font installed for this user, for the prompt's icons;
#   - the AutoHotkey scripts in windows/autohotkey started at login, a shortcut
#     to a copy elsewhere pointed at them;
#   - the programs it needs and does not find, named with how to get them.

param([string]$Theme, [switch]$Dry)
$ErrorActionPreference = 'Stop'

$dotfiles = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$themes = Get-ChildItem (Join-Path $dotfiles 'terminal\herdr-app\themes') -Filter *.json | ForEach-Object BaseName
function Say([string]$line) { if ($Dry) { "would: $line" } else { $line } }

# --- The machine's theme ----------------------------------------------------------

$sshDir = Join-Path $HOME '.ssh'
$hostTheme = Join-Path $sshDir 'host-theme'
$current = if (Test-Path $hostTheme) {
  (Get-Content $hostTheme | Where-Object { $_ -notmatch '^\s*(#|$)' } | Select-Object -First 1) -split '\s+' | Where-Object { $_ } | Select-Object -First 1
}
if (-not $Theme) { $Theme = $current }
if (-not $Theme) { "no theme yet: the machine keeps no colour of its own until a run with -Theme <name>, one of: $($themes -join ', ')" }
elseif ($Theme -notin $themes) { throw "No theme '$Theme': pick one of $($themes -join ', ')" }
elseif ($Theme -ne $current) {
  Say "~/.ssh/host-theme: $Theme"
  if (-not $Dry) { $null = New-Item -ItemType Directory -Force $sshDir; Set-Content -Encoding utf8 $hostTheme $Theme }
}
$sshThemes = Join-Path $sshDir 'themes'
if (-not (Test-Path $sshThemes)) {
  Say "~/.ssh/themes from shell/ssh-themes.example: edit it to name the machines this one reaches"
  if (-not $Dry) { Copy-Item (Join-Path $dotfiles 'shell\ssh-themes.example') $sshThemes }
}

# --- PowerShell profile -----------------------------------------------------------

$profilePath = $PROFILE.CurrentUserCurrentHost
$line = '. "$HOME\.dotfiles\terminal\powershell\profile.ps1"'
$existing = if (Test-Path $profilePath) { Get-Content -Raw $profilePath }
if ("$existing".Trim() -ne $line) {
  Say "$profilePath dot-sources terminal/powershell/profile.ps1"
  if (-not $Dry) {
    $null = New-Item -ItemType Directory -Force (Split-Path $profilePath)
    if ($existing -and -not (Test-Path "$profilePath.before-dotfiles")) { Copy-Item $profilePath "$profilePath.before-dotfiles" }
    Set-Content -Encoding utf8 $profilePath $line
  }
}

# --- The Herdr app ----------------------------------------------------------------

. (Join-Path $dotfiles 'terminal\herdr-app\sync.ps1')
Sync-HerdrApp -Install -Dry:$Dry

$appHome = $env:HERDR_APP_HOME ?? (Join-Path $HOME '.config\herdr-app')
$layout = Join-Path $appHome 'layouts\personal.json'
if (-not (Test-Path $layout)) {
  Say "herdr-app: layouts/personal.json"
  if (-not $Dry) {
    $null = New-Item -ItemType Directory -Force (Split-Path $layout)
    Copy-Item (Join-Path $dotfiles 'terminal\herdr-app\layouts\personal.json') $layout
  }
}
# Show it now, as install.sh does on the Macs: its pane header (mods/
# machine-pane) is what paints panes on other machines in their colours. When
# the app is not running, pick it there (ctrl-shift-l).
$shared = Join-Path $appHome 'shared.json'
$shown = if (Test-Path $shared) { (Get-Content -Raw $shared | ConvertFrom-Json -AsHashtable).layout }
if ($shown -ne 'personal' -and (Get-Command herdr-app -ErrorAction SilentlyContinue)) {
  Say "herdr-app: show the personal layout"
  if (-not $Dry) { try { herdr-app do layout.switch --name personal *> $null } catch {} }
}

$settings = Join-Path $appHome 'settings.json'
$s = if (Test-Path $settings) { Get-Content -Raw $settings | ConvertFrom-Json -AsHashtable } else { @{} }
if ($Theme -and $s.theme -ne $Theme) {
  Say "herdr-app: theme $Theme"
  if (-not $Dry) {
    if ((Test-Path $settings) -and -not (Test-Path "$settings.before-dotfiles")) { Copy-Item $settings "$settings.before-dotfiles" }
    $s.theme = $Theme
    $s | ConvertTo-Json -Depth 10 | Set-Content -Encoding utf8 $settings
  }
}

# --- Claude Code's status line ----------------------------------------------------

# shell/_tools/claude/statusline.ps1, which also feeds the usage mod; only the
# "statusLine" key of ~/.claude/settings.json is set, the rest left as it is.
$claudeSettings = Join-Path $HOME '.claude\settings.json'
$cs = if (Test-Path $claudeSettings) { Get-Content -Raw $claudeSettings | ConvertFrom-Json -AsHashtable } else { [ordered]@{} }
# The full path: Claude Code may run it in a shell that does not expand ~.
$statusCmd = 'pwsh -NoProfile -File "' + ((Join-Path $dotfiles 'shell\_tools\claude\statusline.ps1') -replace '\\', '/') + '"'
if ($cs.statusLine.command -ne $statusCmd) {
  Say "~/.claude/settings.json: the status line"
  if (-not $Dry) {
    $null = New-Item -ItemType Directory -Force (Split-Path $claudeSettings)
    if ((Test-Path $claudeSettings) -and -not (Test-Path "$claudeSettings.before-dotfiles")) { Copy-Item $claudeSettings "$claudeSettings.before-dotfiles" }
    $cs.statusLine = [ordered]@{ type = 'command'; command = $statusCmd; refreshInterval = 30 }
    $cs | ConvertTo-Json -Depth 20 | Set-Content -Encoding utf8 $claudeSettings
  }
}

# --- Font -------------------------------------------------------------------------

$fontDir = Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Fonts'
$fontKey = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Fonts'
foreach ($font in Get-ChildItem (Join-Path $dotfiles 'fonts\Meslo') -Filter *.ttf) {
  if ((Test-Path (Join-Path $fontDir $font.Name)) -or (Test-Path (Join-Path $env:WINDIR "Fonts\$($font.Name)"))) { continue }
  Say "font: $($font.Name)"
  if (-not $Dry) {
    $null = New-Item -ItemType Directory -Force $fontDir
    Copy-Item $font.FullName $fontDir
    $null = New-ItemProperty -Path $fontKey -Name "$($font.BaseName) (TrueType)" -Value (Join-Path $fontDir $font.Name) -Force
  }
}

# --- AutoHotkey at login ----------------------------------------------------------

$startup = [Environment]::GetFolderPath('Startup')
foreach ($ahk in Get-ChildItem (Join-Path $dotfiles 'windows\autohotkey') -Filter *.ahk) {
  $lnk = Join-Path $startup "$($ahk.BaseName).lnk"
  # Opens the shortcut there is, or a new one with no target yet.
  $shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
  $was = $shortcut.TargetPath
  if ($was -eq $ahk.FullName) { continue }
  Say ("at login: $($ahk.Name)" + $(if ($was) { ", instead of $was" }))
  if (-not $Dry) {
    $shortcut.TargetPath = $ahk.FullName
    $shortcut.WorkingDirectory = $ahk.DirectoryName
    $shortcut.Save()
  }
}

# --- What is missing --------------------------------------------------------------

$needs = [ordered]@{
  'git'        = 'winget install Git.Git'
  'oh-my-posh' = 'winget install JanDeDobbeleer.OhMyPosh'
  'claude'     = 'irm https://claude.ai/install.ps1 | iex'
  'hc'         = 'the Herdr app and herdr-core, from herdr.dev'
  'herdr-app'  = 'the Herdr app, from herdr.dev'
}
foreach ($cmd in $needs.Keys) {
  if (-not (Get-Command $cmd -ErrorAction SilentlyContinue)) { "missing: $cmd ($($needs[$cmd]))" }
}
if (-not (Test-Path 'HKLM:\SOFTWARE\AutoHotkey') -and -not (Get-Command AutoHotkey*.exe -ErrorAction SilentlyContinue)) {
  "missing: AutoHotkey v1.1, which runs windows/autohotkey (autohotkey.com)"
}

# The PowerShell profile for the Windows machines, dot-sourced from $PROFILE
# (windows/install.ps1 writes that one line). The Windows side of shell/dj.sh
# and shell/ssh-theme.sh.
#
# The machine's theme is the first word of ~/.ssh/host-theme, as on the Macs: a
# flavour with a terminal/herdr-app/themes/<name>.json (manjuu, mocha, shiba,
# ...). It picks the Herdr app's theme (install.ps1), the colours a Herdr pane
# paints itself in, and the oh-my-posh palette. Another machine gets its own by
# writing another name there.

$dotfiles = Join-Path $HOME '.dotfiles'

$hostThemeFile = Join-Path $HOME '.ssh\host-theme'
$env:DOTFILES_THEME = if (Test-Path $hostThemeFile) {
  (Get-Content $hostThemeFile | Where-Object { $_ -notmatch '^\s*(#|$)' } | Select-Object -First 1) -split '\s+' |
    Where-Object { $_ } | Select-Object -First 1
}
$themeFile = Join-Path $dotfiles "terminal\herdr-app\themes\$env:DOTFILES_THEME.json"
$theme = if ($env:DOTFILES_THEME -and (Test-Path $themeFile)) { Get-Content -Raw $themeFile | ConvertFrom-Json }

# The prompt: one config, a palette per flavour picked by DOTFILES_THEME.
if (Get-Command oh-my-posh -ErrorAction SilentlyContinue) {
  oh-my-posh init pwsh --config (Join-Path $dotfiles 'terminal\oh-my-posh\dotfiles.omp.json') | Invoke-Expression
}

# Herdr: paint this pane in the machine's background, text and cursor colours,
# as ssh-theme.sh does on the Macs. The Herdr app drops colours a pane sends
# while it is not on screen, so they go out again at every prompt. Only inside
# Herdr: elsewhere the terminal keeps its own.
if ($env:HC_TERMINAL_ID -and $theme) {
  $esc = [char]27; $bel = [char]7
  $script:HerdrTheme = "$esc]11;$($theme.background)$bel$esc]10;$($theme.foreground)$bel"
  if ($theme.cursor) { $script:HerdrTheme += "$esc]12;$($theme.cursor)$bel" }
  [Console]::Write($script:HerdrTheme)
  $script:HerdrPrompt = $function:prompt
  function global:prompt { [Console]::Write($script:HerdrTheme); & $script:HerdrPrompt }
}

# btop4win from WinGet, which puts it under a versioned package folder.
$btop = Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages", "$env:ProgramFiles\WinGet\Packages" -Directory -Filter 'aristocratos.btop4win*' -ErrorAction SilentlyContinue |
  Get-ChildItem -Recurse -File -Filter 'btop4win.exe' | Select-Object -First 1
if ($btop) { Set-Alias -Name btop -Value $btop.FullName }

# Same as the zsh aliases in shell/dj.sh.
Set-Alias -Name cl -Value Clear-Host
function dotfiles { Set-Location $dotfiles }

# The Windows hdupdate: shell/_tools/herdr/hdupdate.ps1.
function hdupdate { pwsh -NoProfile -File (Join-Path $dotfiles 'shell\_tools\herdr\hdupdate.ps1') @args }

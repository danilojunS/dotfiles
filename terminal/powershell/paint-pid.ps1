# Paint this machine's colours into the console of another process, the
# Windows side of _ssh_theme_paint_pid in shell/ssh-theme.sh. The Herdr app
# forgets the colours a pane's shell sent when the app restarts, and drops the
# ones sent while the pane is not on screen; a pane at its prompt or running an
# agent sends none again. terminal/herdr-app/mods/machine-pane runs this (through
# `hc exec` on the pane's machine) for each Windows pane it shows.
#
#   paint-pid.ps1 <pid> [-Background rrggbb]
#
# It attaches to the console of <pid> (the pane's shell, under herdr-core's
# ConPTY) and writes OSC 11/10/12 there, which reaches the pane as if the shell
# had printed it. The colours are the theme in ~/.ssh/host-theme, as
# terminal/powershell/profile.ps1 paints them; -Background overrides the
# background (for a test).

param([Parameter(Mandatory)][int]$ProcessId, [string]$Background)
$ErrorActionPreference = 'Stop'

$hostTheme = Join-Path $HOME '.ssh\host-theme'
$name = if (Test-Path $hostTheme) {
  (Get-Content $hostTheme | Where-Object { $_ -notmatch '^\s*(#|$)' } | Select-Object -First 1) -split '\s+' |
    Where-Object { $_ } | Select-Object -First 1
}
$themeFile = Join-Path $HOME ".dotfiles\terminal\herdr-app\themes\$name.json"
$theme = if ($name -and (Test-Path $themeFile)) { Get-Content -Raw $themeFile | ConvertFrom-Json }
if (-not $theme -and -not $Background) { exit 0 }

$esc = [char]27; $bel = [char]7
$bg = if ($Background) { "#$($Background.TrimStart('#'))" } else { $theme.background }
$out = "$esc]11;$bg$bel"
if ($theme.foreground) { $out += "$esc]10;$($theme.foreground)$bel" }
if ($theme.cursor) { $out += "$esc]12;$($theme.cursor)$bel" }

if (-not ('PaintPid.Console' -as [type])) {
  Add-Type -Namespace PaintPid -Name Console -MemberDefinition @'
[DllImport("kernel32.dll", SetLastError = true)] public static extern bool FreeConsole();
[DllImport("kernel32.dll", SetLastError = true)] public static extern bool AttachConsole(uint pid);
[DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
public static extern IntPtr CreateFileW(string name, uint access, uint share, IntPtr sa, uint disposition, uint flags, IntPtr template);
[DllImport("kernel32.dll", SetLastError = true)] public static extern bool GetConsoleMode(IntPtr h, out uint mode);
[DllImport("kernel32.dll", SetLastError = true)] public static extern bool SetConsoleMode(IntPtr h, uint mode);
[DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
public static extern bool WriteConsoleW(IntPtr h, string text, uint length, out uint written, IntPtr reserved);
[DllImport("kernel32.dll", SetLastError = true)] public static extern bool CloseHandle(IntPtr h);
'@
}
$c = [PaintPid.Console]
$null = $c::FreeConsole()
if (-not $c::AttachConsole([uint32]$ProcessId)) { throw "cannot attach to the console of $ProcessId" }
try {
  # GENERIC_READ|GENERIC_WRITE, FILE_SHARE_READ|FILE_SHARE_WRITE, OPEN_EXISTING
  $h = $c::CreateFileW('CONOUT$', [uint32]3221225472, 3, [IntPtr]::Zero, 3, 0, [IntPtr]::Zero)
  if ($h -eq [IntPtr]-1) { throw 'cannot open CONOUT$' }
  $mode = 0
  $null = $c::GetConsoleMode($h, [ref]$mode)
  $null = $c::SetConsoleMode($h, $mode -bor 0x4)  # ENABLE_VIRTUAL_TERMINAL_PROCESSING
  $written = 0
  $null = $c::WriteConsoleW($h, $out, [uint32]$out.Length, [ref]$written, [IntPtr]::Zero)
  $null = $c::SetConsoleMode($h, $mode)
  $null = $c::CloseHandle($h)
} finally {
  $null = $c::FreeConsole()
}

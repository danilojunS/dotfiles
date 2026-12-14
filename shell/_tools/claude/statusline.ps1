# Claude Code status line for Windows: what statusline.sh beside it does on the
# Macs. How full the context window is, the git branch, the worktree name (or
# "main" on the main checkout), any /loop or cron jobs the session has running;
# and the plan's limits written to ~/.cache/claude-usage.json for the usage mod
# in the Herdr app's sidebar (terminal/herdr-app/mods/usage).
# Claude Code pipes the session as JSON on stdin; windows/install.ps1 points
# ~/.claude/settings.json here.

$ErrorActionPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$raw = [Console]::In.ReadToEnd()
$in = $raw | ConvertFrom-Json
$dir = $in.workspace.current_dir ?? $in.cwd ?? $PWD.Path

$e = [char]27
function C([string]$color, [string]$text) {
  $code = @{ red = 31; green = 32; yellow = 33; magenta = 35; cyan = 36; gray = 90 }[$color]
  "$e[${code}m$text$e[0m"
}
$out = ''

# Context window: a 10-cell bar and the percentage used, green up to 50%, then
# yellow, red from 80% (auto-compact is near). Absent before the first reply.
$pct = $in.context_window.used_percentage
if ($null -ne $pct) {
  $pct = [int][Math]::Floor([double]$pct)
  $filled = [Math]::Min(10, [int][Math]::Floor(($pct + 5) / 10))
  $color = $pct -ge 80 ? 'red' : ($pct -ge 50 ? 'yellow' : 'green')
  $out += (C $color ('█' * $filled)) + (C gray ('░' * (10 - $filled))) + ' ' + (C $color "$pct%") + '  '
}

$inside = git -C $dir rev-parse --is-inside-work-tree 2>$null
if ($inside -eq 'true') {
  $branch = git -C $dir symbolic-ref --short -q HEAD 2>$null
  if (-not $branch) { $branch = git -C $dir rev-parse --short HEAD 2>$null }
  $out += C magenta " $branch"
  # A linked worktree has its own git dir under the main repo's .git/worktrees.
  $gitdir = git -C $dir rev-parse --absolute-git-dir 2>$null
  $common = git -C $dir rev-parse --path-format=absolute --git-common-dir 2>$null
  if ($gitdir -ne $common) { $out += '  ' + (C yellow (Split-Path -Leaf (git -C $dir rev-parse --show-toplevel 2>$null))) }
  else { $out += '  ' + (C yellow 'main') }
  if (git -C $dir status --porcelain 2>$null | Select-Object -First 1) { $out += ' ' + (C red '*') }
}

# Loop and crons, worked out from the transcript by statusline-jobs.py, as on
# the Macs: when a /loop wakes next, when the next cron job runs.
$transcript = $in.transcript_path
if ($transcript -and (Test-Path -LiteralPath $transcript) -and
    (Select-String -LiteralPath $transcript -Pattern '"name":"(CronCreate|ScheduleWakeup)"' -Quiet)) {
  $started = 0
  $reg = Select-String -Path "$HOME/.claude/sessions/*.json" -SimpleMatch "`"sessionId`":`"$($in.session_id)`"" -List | Select-Object -First 1
  if ($reg) { $started = (Get-Content -Raw $reg.Path | ConvertFrom-Json).startedAt ?? 0 }
  $loop, $cron, $jobs = "$(python -I (Join-Path $PSScriptRoot 'statusline-jobs.py') $transcript $started 2>$null)" -split ' '
  # A time today as HH:MM, a later one with its day too.
  function When([long]$t) {
    $d = [DateTimeOffset]::FromUnixTimeSeconds($t).LocalDateTime
    $d.Date -eq [DateTime]::Today ? $d.ToString('HH:mm') : $d.ToString('dd/MM HH:mm')
  }
  if ([long]$loop) { $out += '  ' + (C cyan " $(When $loop)") }
  if ([long]$cron) { $out += '  ' + (C cyan (" $(When $cron)" + ([long]$jobs -gt 1 ? " ($jobs)" : ''))) }
}

# Plan limits for the usage mod: the rate_limits Claude Code sends here. Every
# session writes there, an idle one with the numbers of its last reply, so each
# window keeps the newest reading: the later reset, and for the same reset the
# higher use.
if ($in.rate_limits) {
  $f = Join-Path $HOME '.cache\claude-usage.json'
  $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  function Sec($v) {
    if ($null -eq $v) { return $null }
    if ($v -is [string]) {
      $n = 0.0
      if ([double]::TryParse($v, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$n)) { $v = $n }
      else { $d = [DateTimeOffset]::MinValue; if ([DateTimeOffset]::TryParse($v, [Globalization.CultureInfo]::InvariantCulture, 'AssumeUniversal', [ref]$d)) { return $d.ToUnixTimeSeconds() }; return $null }
    }
    if ($v -is [datetime]) { return ([DateTimeOffset]$v.ToUniversalTime()).ToUnixTimeSeconds() }
    $v = [double]$v
    [long][Math]::Floor($v -gt 1e12 ? $v / 1000 : $v)
  }
  $old = @{}
  if (Test-Path $f) { try { $old = (Get-Content -Raw $f | ConvertFrom-Json -AsHashtable).windows ?? @{} } catch { $old = @{} } }
  $windows = [ordered]@{}
  foreach ($k in $old.Keys) { $windows[$k] = $old[$k] }
  foreach ($prop in $in.rate_limits.PSObject.Properties) {
    $v = $prop.Value
    if ($v -isnot [psobject] -or $v.used_percentage -isnot [ValueType]) { continue }
    $n = [ordered]@{ used = $v.used_percentage; resets = (Sec $v.resets_at) }
    $p = $old[$prop.Name]
    $windows[$prop.Name] =
      if ($null -eq $p -or $null -eq $p.resets -or $null -eq $n.resets) { $n }
      elseif ($p.resets -gt $n.resets -and $p.resets -gt $now) { $p }
      elseif ($p.resets -eq $n.resets -and $p.used -gt $n.used) { $p }
      else { $n }
  }
  $tmp = "$f.$PID"
  try {
    $null = New-Item -ItemType Directory -Force (Split-Path $f)
    [IO.File]::WriteAllText($tmp, ([ordered]@{ updated = $now; windows = $windows } | ConvertTo-Json -Depth 5 -Compress))
    Move-Item -Force $tmp $f
  } catch { Remove-Item -Force $tmp }
}

$out

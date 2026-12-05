# hdupdate for Windows (PowerShell 7): what shell/_tools/herdr/hdupdate.sh does
# on the Macs, for this machine's herdr-core panes:
#
#   - Claude Code is updated and each idle session restarted on the new
#     version (/exit, then `claude --resume <id>` in the folder it works in),
#     its background sessions (claude --bg) respawned;
#   - Codex is updated and each idle session restarted the same way (/quit,
#     then `codex resume <id>`);
#   - shells are left alone: pwsh cannot replace itself as `exec zsh` does, and
#     its profile is not part of the dotfiles.
#
#   hdupdate [-n] [-a] [--all]
#     -n     skip the updates, only say what would be done
#     -a     restart sessions already on the installed version too
#     --all  every machine: this one, then each connected machine in
#            `hc machine ls`, running its own hdupdate.sh with the same flags.
#            A machine is left out when its hdupdate differs from this
#            checkout's (pull its dotfiles first).
#
# The same rules as on the Macs: a session restarts only when idle, with an
# empty prompt, no /loop waiting, no cron job due within 3 minutes, and never
# in the pane this runs in. Cron jobs are read from the transcript and the
# session is asked to make them again once back.
#
# Windows differences: herdr-core names the pane's pwsh as its foreground
# program, so Claude Code and Codex are found in the pane's process tree; and
# with no lsof, a Codex is out of date when it started before codex.exe was
# last written, and its session id is the one /quit prints.

$ErrorActionPreference = 'Continue'
$dry = $false; $all = $false; $machines = $false; $raw = $false
foreach ($a in $args) {
  switch -CaseSensitive ($a) {
    '-n' { $dry = $true }
    '-a' { $all = $true }
    '--all' { $machines = $true }
    '--raw' { $raw = $true }
    default { [Console]::Error.WriteLine('usage: hdupdate [-n] [-a] [--all]'); exit 2 }
  }
}
$localFlags = @(); if ($dry) { $localFlags += '-n' }; if ($all) { $localFlags += '-a' }

$null = hc ls --json 2>$null
if ($LASTEXITCODE -ne 0) { [Console]::Error.WriteLine('hdupdate: herdr-core is not running'); exit 1 }

$here = $PSScriptRoot
$jobsPy = Join-Path $here '..\claude\statusline-jobs.py'

# --- The summary ------------------------------------------------------------------

function Write-Report([string[]]$lines) {
  $done = @(); $skipped = @(); $shells = @(); $failed = @(); $same = 0; $would = 0
  foreach ($line in $lines) {
    if ($line -like '*could not be asked*') { $failed += $line }
    elseif ($line -match ': (restarted|respawned) |: shell reloaded$') { $done += $line }
    elseif ($line -like '*: would *') { $would++ }
    elseif ($line -like '*: already on *') { $same++ }
    elseif ($line -match '^\S+ \(.*\): skipped, |^bg .*: skipped, ') { $skipped += $line }
    elseif ($line -like '*: skipped, *') { $shells += $line }
    elseif ($line -match ': did not |did not come back| failed') { $failed += $line }
  }
  $s = $PSStyle
  ''
  "$($s.Bold)── summary ──$($s.Reset)"
  if ($done) { "$($s.Foreground.Green)restarted ($($done.Count)):$($s.Reset)"; $done | ForEach-Object { "  $_" } }
  if ($would) { "$($s.Foreground.Green)would restart or reload: $would$($s.Reset)" }
  if ($same) { "$($s.Foreground.BrightBlack)already up to date: $same$($s.Reset)" }
  if ($skipped) {
    "$($s.Foreground.Yellow)$($s.Bold)SKIPPED ($($skipped.Count)):$($s.Reset)"
    $skipped | ForEach-Object { '  ⚠ ' + ($_ -replace ': skipped, ', ' — ') }
  }
  if ($shells) { "$($s.Foreground.BrightBlack)shells left alone: $($shells.Count)$($s.Reset)" }
  if ($failed) { "$($s.Foreground.Red)$($s.Bold)FAILED ($($failed.Count)):$($s.Reset)"; $failed | ForEach-Object { "  ✗ $_" } }
  if (-not ($done.Count + $would + $same + $skipped.Count + $failed.Count)) { 'nothing to do' }
}

# --- Every machine ----------------------------------------------------------------

# What a machine's hdupdate is made of, to tell whether it runs the one checked
# out here. Git may have written this checkout with CRLF: hashed without it.
$hdFiles = 'shell/_tools/herdr/hdupdate.sh', 'shell/_tools/claude/ccupdate.sh', 'shell/_tools/claude/statusline-jobs.py'

if ($machines) {
  $root = (Resolve-Path (Join-Path $here '..\..\..')).Path
  $bytes = [Collections.Generic.List[byte]]::new()
  foreach ($f in $hdFiles) { $bytes.AddRange([byte[]]([IO.File]::ReadAllBytes((Join-Path $root $f)) | Where-Object { $_ -ne 13 })) }
  $ours = (-join ([Security.Cryptography.SHA1]::HashData($bytes.ToArray()) | ForEach-Object { $_.ToString('x2') })).Substring(0, 12)

  $jobs = @()
  foreach ($m in (hc machine ls --json | ConvertFrom-Json).machines) {
    if ($m.state -ne 'connected') { "$($m.name) (machine): skipped, $($m.state)"; continue }
    $jobs += Start-ThreadJob -ArgumentList $m.name, $ours, ($hdFiles -join ' '), ($localFlags -join ' ') -ScriptBlock {
      param($name, $ours, $files, $flags)
      $theirs = hc exec --on $name /bin/sh -c "cd .dotfiles && cat $files | shasum | cut -c1-12" 2>$null
      if ("$theirs".Trim() -ne $ours) { return "$name (machine): skipped, its hdupdate differs from this one's: pull its dotfiles first" }
      # hc exec prints what it ran only once it is done, and ends it after 600s.
      $out = hc exec --on $name --timeout 600 /bin/zsh -lc "zsh ~/.dotfiles/shell/_tools/herdr/hdupdate.sh --raw $flags 2>&1"
      $code = $LASTEXITCODE
      # A pane's line as its address there (mini/t3), any other line under its name.
      foreach ($l in $out) { if ($l -match '^(t\w+|bg)[ :]') { "$name/$l" } elseif ($l) { "${name}: $l" } }
      if ($code -ne 0) { "$name (machine): hdupdate failed, exit $code" }
    }
  }
  $lines = @(& pwsh -NoProfile -File $PSCommandPath --raw @localFlags 2>&1 | ForEach-Object { "$_" })
  $lines | ForEach-Object { $_ }
  foreach ($j in $jobs) { $r = @(Receive-Job $j -Wait -AutoRemoveJob); $r; $lines += $r }
  Write-Report $lines
  exit
}

# --- Updates ----------------------------------------------------------------------

if (-not $dry) {
  claude update | Out-Host
  if ($LASTEXITCODE -ne 0) { [Console]::Error.WriteLine('hdupdate: Claude Code did not update, restarting onto the version installed') }
  if (Get-Command codex -ErrorAction SilentlyContinue) {
    codex update | Out-Host
    if ($LASTEXITCODE -ne 0) { [Console]::Error.WriteLine('hdupdate: Codex did not update, restarting onto the version installed') }
  }
}
$claudeLatest = ((claude --version) -split ' ')[0]
"installed Claude Code: $claudeLatest"
$codexExe = (Get-Command codex -ErrorAction SilentlyContinue).Source
if ($codexExe) { "installed Codex: $(((codex --version) -split ' ')[-1])" }

# --- The panes, each on its own thread --------------------------------------------

# Run on every pane's thread: what a restart needs.
$lib = {
  function Get-Descendant($root, $procs) {
    $kids = @($procs | Where-Object ParentProcessId -eq $root)
    foreach ($k in $kids) { $k; Get-Descendant $k.ProcessId $procs }
  }
  # The pane's agent: a process of that name under the pane's own process.
  function Find-Agent($pane, $exe) {
    $info = hc get $pane --json 2>$null | ConvertFrom-Json
    if (-not $info) { return }
    $procs = Get-CimInstance Win32_Process
    Get-Descendant $info.pid $procs | Where-Object Name -eq $exe | Select-Object -First 1
  }
  function Get-Screen($pane) { hc read $pane 2>$null }
  # The screen with its colours: a viewer that only watches gets the whole
  # screen repainted, styles and all, and never types or resizes.
  function Get-ScreenAnsi($pane) {
    $psi = [Diagnostics.ProcessStartInfo]::new('hc', "attach --observe $pane")
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardInput = $true; $psi.UseShellExecute = $false
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $p = [Diagnostics.Process]::Start($psi); $t = $p.StandardOutput.ReadToEndAsync()
    Start-Sleep -Milliseconds 1000
    if (-not $p.HasExited) { $p.Kill() }
    $t.Result -replace "`r", ''
  }
  # After the prompt mark, the first character that is not blank (nor, for
  # Codex, one of its animated braille dots): dimmed or missing means empty,
  # anything else is a draft.
  function Test-Dimmed([string]$rest) {
    $dim = $false
    foreach ($m in [regex]::Matches($rest, '\e\[([0-9;]*)m|([\s⠀-⣿])|(.)')) {
      if ($m.Groups[1].Success) {
        $p = [Collections.Generic.Queue[string]]::new([string[]](($m.Groups[1].Value ? $m.Groups[1].Value : '0') -split ';'))
        while ($p.Count) {
          $x = [int]('0' + $p.Dequeue())
          if ($x -eq 38 -or $x -eq 48) { $mode = $p.Dequeue(); 1..($mode -eq '5' ? 1 : 3) | ForEach-Object { if ($p.Count) { $null = $p.Dequeue() } } }
          elseif ($x -eq 0 -or $x -eq 22) { $dim = $false }
          elseif ($x -eq 2) { $dim = $true }
        }
      } elseif ($m.Groups[3].Success) { return $dim }
    }
    $true
  }
  # Claude Code: the last "❯" line, right above the box's bottom rule.
  function Test-ClaudePromptEmpty($pane) {
    $l = (Get-ScreenAnsi $pane) -split "`n"
    $i = -1
    for ($k = 0; $k -lt $l.Count; $k++) { if ($l[$k] -match '^(?:\e\[[0-9;]*m)*❯') { $i = $k } }
    if ($i -lt 0) { return $false }
    $next = if ($i + 1 -lt $l.Count) { $l[$i + 1] -replace '\e\[[0-9;]*m', '' } else { '' }
    if ($next -notmatch '^─') { return $false }
    Test-Dimmed ($l[$i] -replace '^.*?❯', '')
  }
  # Codex: the last "›" line.
  function Test-CodexPromptEmpty($pane) {
    $line = ((Get-ScreenAnsi $pane) -split "`n" | Where-Object { $_ -match '›' } | Select-Object -Last 1)
    if (-not $line) { return $false }
    Test-Dimmed ($line -replace '^.*?›', '')
  }
  function Wait-Until([scriptblock]$cond) {
    for ($i = 0; $i -lt 30; $i++) { if (& $cond) { return $true }; Start-Sleep -Milliseconds 500 }
    $false
  }
  function Test-Alive($id) { [bool](Get-Process -Id $id -ErrorAction SilentlyContinue) }
  # A Windows command line as its words.
  function Split-CommandLine([string]$cl) {
    [regex]::Matches($cl, '"((?:\\"|[^"])*)"|(\S+)') | ForEach-Object {
      if ($_.Groups[1].Success) { $_.Groups[1].Value -replace '\\"', '"' } else { $_.Groups[2].Value }
    }
  }
  function Quote([string]$s) { "'" + ($s -replace "'", "''") + "'" }
  function Short([string]$p) { $p -replace ('^' + [regex]::Escape($HOME)), '~' }

  function Get-Scheduled($transcript, $reg, [switch]$Jobs) {
    $a = @($jobsPy, $transcript, "$($reg.startedAt)") + ($Jobs ? @('--jobs') : @())
    python -I @a 2>$null
  }

  function Restart-Claude($pane, $state) {
    if ($pane -eq $env:HC_TERMINAL_ID) { return "${pane}: skipped, this pane" }
    $proc = Find-Agent $pane 'claude.exe'
    $regFile = $proc ? "$HOME/.claude/sessions/$($proc.ProcessId).json" : $null
    if (-not $regFile -or -not (Test-Path $regFile)) { return "${pane}: skipped, no Claude Code session found" }
    $claudePid = $proc.ProcessId
    $reg = Get-Content $regFile -Raw | ConvertFrom-Json
    $id = $reg.sessionId
    $label = "$pane ($($reg.name ?? $id))"
    $latest = $claudeLatest

    if (-not $all -and $reg.version -eq $latest) { return "${label}: already on $($reg.version)" }
    if ($reg.status -eq 'shell') { return "${label}: skipped, a background shell is still running" }
    # Any command Claude Code runs (a Bash call in the background, a Monitor)
    # is a child sourcing its shell snapshot.
    if (Get-CimInstance Win32_Process -Filter "ParentProcessId=$claudePid" | Where-Object CommandLine -like '*shell-snapshots*') {
      return "${label}: skipped, a command it started is still running"
    }
    if ($state -notin 'idle', 'done' -or $reg.status -ne 'idle') {
      return "${label}: skipped, working (herdr-core: $state, Claude Code: $($reg.status))"
    }

    # Where the session is now: the transcript's last folder since this process
    # started, else the one it was started in.
    $cwd = $reg.cwd
    $crons = $null
    $transcript = Get-ChildItem "$HOME/.claude/projects/*/$id.jsonl" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($transcript) {
      $started = [DateTimeOffset]::FromUnixTimeMilliseconds([long]$reg.startedAt).UtcDateTime
      foreach ($l in (Get-Content $transcript.FullName -Tail 200)) {
        try { $e = $l | ConvertFrom-Json -ErrorAction Stop } catch { continue }
        if ($e.cwd -and $e.timestamp -and ([datetime]$e.timestamp).ToUniversalTime() -ge $started -and (Test-Path -LiteralPath $e.cwd)) { $cwd = $e.cwd }
      }
      # Neither a /loop's next wakeup nor a cron job comes back on resume.
      $loop, $cron, $njobs = "$(Get-Scheduled $transcript.FullName $reg)" -split ' '
      if ([long]$loop) { return "${label}: skipped, a /loop is waiting" }
      if ([long]$njobs -and [long]$cron -and [long]$cron - [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() -lt 180) {
        return "${label}: skipped, a cron job of its own runs in under 3 minutes"
      }
      if ([long]$njobs) {
        $crons = "$(Get-Scheduled $transcript.FullName $reg -Jobs)"
        if ($crons -notmatch '^\[.+\]$') { $crons = $null }
      }
    }
    if (-not (Test-ClaudePromptEmpty $pane)) { return "${label}: skipped, prompt has a draft" }

    # Keep the flags it was started with, minus the resume/continue ones.
    $argv = @(Split-CommandLine $proc.CommandLine | Select-Object -Skip 1)
    $keep = @()
    for ($i = 0; $i -lt $argv.Count; $i++) {
      switch -Regex ($argv[$i]) {
        '^(-c|--continue)$' { break }
        '^(-r|--resume)$' { if ($i + 1 -lt $argv.Count -and $argv[$i + 1] -notlike '-*') { $i++ }; break }
        '^--resume=' { break }
        default { $keep += $argv[$i] }
      }
    }
    $ncrons = $crons ? @($crons | ConvertFrom-Json).Count : 0

    if ($dry) {
      return "${label}: would restart $($reg.version) -> $latest in $(Short $cwd)" + ($ncrons ? ", then have it make its $ncrons cron job(s) again" : '')
    }

    $null = hc send $pane '/exit'
    # On the way out it may ask to stop its cron jobs (yes, when we have them
    # to make again), then, in a worktree, whether to keep it (keep it).
    $stopAsked = { (Get-Screen $pane) -match '❯ 1\. Exit and stop tasks' }
    $keepAsked = { (Get-Screen $pane) -match '❯ 1\. Keep worktree' }
    foreach ($round in 1, 2) {
      if (-not (Wait-Until { -not (Test-Alive $claudePid) -or (& $stopAsked) -or (& $keepAsked) })) { break }
      if (-not (Test-Alive $claudePid)) { break }
      if ((& $stopAsked) -and -not $crons) {
        $null = hc keys $pane esc
        return "${label}: skipped, it has cron jobs hdupdate could not read"
      }
      $null = hc keys $pane enter
      Start-Sleep 1
    }
    if (-not (Wait-Until { -not (Test-Alive $claudePid) })) { return "${label}: did not exit, left as it was" }

    $cmd = "Push-Location -LiteralPath $(Quote $cwd); claude $(($keep | ForEach-Object { Quote $_ }) -join ' ') --resume $id; Pop-Location"
    $null = hc send $pane $cmd
    $back = Wait-Until {
      $p = Find-Agent $pane 'claude.exe'
      $p -and (Test-Path "$HOME/.claude/sessions/$($p.ProcessId).json") -and
        ((Get-Content "$HOME/.claude/sessions/$($p.ProcessId).json" -Raw | ConvertFrom-Json).sessionId -eq $id)
    }
    if (-not $back) { return "${label}: exited but did not come back; resume it with: claude --resume $id" }
    if (-not $crons) { return "${label}: restarted $($reg.version) -> $latest" }
    $ask = "hdupdate restarted this session onto Claude Code $latest, which stopped its cron jobs. Run CronList; then, with CronCreate, make again each job below that it does not list, with the same cron, prompt and recurring, and nothing else; then say in one line what is scheduled. Jobs: $crons"
    if ((Wait-Until { Test-ClaudePromptEmpty $pane }) -and $(hc send $pane $ask > $null; $LASTEXITCODE -eq 0)) {
      return "${label}: restarted $($reg.version) -> $latest, asked to make its $ncrons cron job(s) again"
    }
    "${label}: restarted $($reg.version) -> $latest, but its cron jobs could not be asked for again: they are stopped"
  }

  function Restart-Codex($pane, $state) {
    if ($pane -eq $env:HC_TERMINAL_ID) { return "${pane}: skipped, this pane" }
    $proc = Find-Agent $pane 'codex.exe'
    if (-not $proc) { return "${pane}: skipped, no Codex process found" }
    $label = "$pane (codex)"
    $exe = $codexExe
    $started = (Get-Process -Id $proc.ProcessId).StartTime
    $stale = $started -lt (Get-Item $exe).LastWriteTime
    if (-not $all -and -not $stale) { return "${label}: already on the installed version" }
    if ($state -notin 'idle', 'done') { return "${label}: skipped, working (herdr-core: $state)" }
    if (-not (Test-CodexPromptEmpty $pane)) { return "${label}: skipped, prompt has a draft" }

    # Keep the options it was started with; a prompt or a resume/fork is dropped.
    $argv = @(Split-CommandLine $proc.CommandLine | Select-Object -Skip 1)
    $keep = @()
    for ($i = 0; $i -lt $argv.Count; $i++) {
      $w = $argv[$i]
      if ($w -in 'resume', 'fork') { $i++ }
      elseif ($w -eq '--last') { }
      elseif ($w -in '-m', '--model', '-c', '--config', '-p', '--profile', '-s', '--sandbox', '-a', '--ask-for-approval', '-C', '--cd', '--enable', '--disable', '-i', '--image', '--add-dir', '--local-provider') {
        $keep += $w, $argv[$i + 1]; $i++
      } elseif ($w -like '-*') { $keep += $w }
    }

    if ($dry) { return "${label}: would restart" + ($stale ? ' onto the installed version' : '') }

    $null = hc send $pane '/quit'
    if (-not (Wait-Until { -not (Test-Alive $proc.ProcessId) })) { return "${label}: did not exit, left as it was" }
    # Codex says on the way out how to continue the session.
    $id = [regex]::Matches((Get-Screen $pane) -join "`n", 'codex resume ([0-9a-f]{8}-[0-9a-f-]{27})') | Select-Object -Last 1 | ForEach-Object { $_.Groups[1].Value }
    if (-not $id) { return "${label}: exited, but printed no session to resume; start it again by hand" }
    $label = "$pane (codex $($id.Substring(0, 8)))"
    # The folder the session works in, as Codex recorded it; else the pane's.
    $cwd = $null
    $rollout = Get-ChildItem "$HOME/.codex/sessions" -Recurse -Filter "rollout-*-$id.jsonl" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($rollout) { try { $cwd = ((Get-Content $rollout.FullName -TotalCount 1) | ConvertFrom-Json).payload.cwd } catch {} }
    if (-not $cwd -or -not (Test-Path -LiteralPath $cwd)) { $cwd = (hc get $pane --json | ConvertFrom-Json).cwd }

    $null = hc send $pane "Push-Location -LiteralPath $(Quote $cwd); codex resume $(($keep | ForEach-Object { Quote $_ }) -join ' ') $id; Pop-Location"
    $back = Wait-Until { $p = Find-Agent $pane 'codex.exe'; $p -and (Get-Process -Id $p.ProcessId).StartTime -ge (Get-Item $exe).LastWriteTime }
    if (-not $back) { return "${label}: exited but did not come back; resume it with: codex resume $id" }
    # Codex asks again at every start while hooks nobody trusted yet are set.
    Start-Sleep 2
    if ((Get-Screen $pane) -match 'Hooks need review') { return "${label}: restarted, waiting on its hooks review" }
    "${label}: restarted onto the installed version"
  }

  # Background sessions (claude --bg) run under Claude Code's daemon, not in a
  # pane: `claude respawn <id>` restarts one on the installed version.
  function Respawn-Bg($agent) {
    $regFile = "$HOME/.claude/sessions/$($agent.pid).json"
    if (-not (Test-Path $regFile)) { return }
    $reg = Get-Content $regFile -Raw | ConvertFrom-Json
    $label = "bg $($agent.id) ($($agent.name ?? $agent.id))"
    $latest = $claudeLatest
    if (-not $all -and $reg.version -eq $latest) { return "${label}: already on $($reg.version)" }
    if ($reg.status -eq 'shell') { return "${label}: skipped, a background shell is still running" }
    if ($reg.status -ne 'idle') { return "${label}: skipped, working" }
    $transcript = Get-ChildItem "$HOME/.claude/projects/*/$($reg.sessionId).jsonl" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($transcript) {
      $loop, $null, $njobs = "$(Get-Scheduled $transcript.FullName $reg)" -split ' '
      if ([long]$loop) { return "${label}: skipped, a /loop is waiting" }
      if ([long]$njobs) { return "${label}: skipped, it has cron jobs: a respawn would lose them" }
    }
    if ($dry) { return "${label}: would respawn $($reg.version) -> $latest" }
    $null = claude respawn $agent.id 2>$null
    if ($LASTEXITCODE -eq 0) { "${label}: respawned $($reg.version) -> $latest" } else { "${label}: respawn failed; try: claude respawn $($agent.id)" }
  }
}

$work = @()

# The Herdr app's mods, themes and keys.json are copies here, not links into
# this repo (git writes no symlinks on this machine), so a pull never reaches
# them. Some copies are changed by hand for Windows (keys.json's ctrl keys, the
# prefix mod's Git bash), so a copy is replaced only while it is still what an
# earlier run wrote, as recorded in herdr-app-copies.json; one changed here is
# left alone and named. The app reloads a replaced copy. Only files already
# copied in; CRLF is ignored and dropped.
$appHome = $env:HERDR_APP_HOME ?? (Join-Path $HOME '.config\herdr-app')
$appRepo = (Resolve-Path (Join-Path $here '..\..\..\terminal\herdr-app')).Path
$copiesFile = Join-Path $env:LOCALAPPDATA 'dotfiles\herdr-app-copies.json'
$copies = @{}
if (Test-Path $copiesFile) { (Get-Content -Raw $copiesFile | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $copies[$_.Name] = $_.Value } }
$sha = { param([byte[]]$b) -join ([Security.Cryptography.SHA1]::HashData($b) | ForEach-Object { $_.ToString('x2') }) }
$appFiles = @('keys.json', 'AGENTS.local.md') |
  ForEach-Object { Get-Item (Join-Path $appRepo $_) -ErrorAction SilentlyContinue }
$appFiles += Get-ChildItem (Join-Path $appRepo 'mods'), (Join-Path $appRepo 'themes') -File -Recurse -ErrorAction SilentlyContinue
foreach ($f in $appFiles) {
  $rel = [IO.Path]::GetRelativePath($appRepo, $f.FullName) -replace '\\', '/'
  $dest = Join-Path $appHome $rel
  if (-not (Test-Path $dest -PathType Leaf)) { continue }
  $new = [byte[]]([IO.File]::ReadAllBytes($f.FullName) | Where-Object { $_ -ne 13 })
  $old = [byte[]]([IO.File]::ReadAllBytes($dest) | Where-Object { $_ -ne 13 })
  if ([Linq.Enumerable]::SequenceEqual($new, $old)) { $copies[$rel] = & $sha $new; continue }
  if ($copies[$rel] -ne (& $sha $old)) {
    $work += @{ kind = 'note'; line = "herdr-app: $rel left alone: it differs from the repo, and is not what hdupdate last wrote" }
    continue
  }
  if ($dry) { $work += @{ kind = 'note'; line = "herdr-app: $rel would be reloaded" }; continue }
  [IO.File]::WriteAllBytes($dest, $new)
  $copies[$rel] = & $sha $new
  $work += @{ kind = 'note'; line = "herdr-app: $rel reloaded" }
}
if (-not $dry) {
  $null = New-Item -ItemType Directory -Force (Split-Path $copiesFile)
  $copies | ConvertTo-Json | Set-Content -Encoding utf8 $copiesFile
}

foreach ($t in (hc ls --json | ConvertFrom-Json).terminals) {
  if ($t.address -like '*/*') { continue }   # other machines' panes: their own hdupdate
  switch ($t.agent) {
    'claude-code' { $work += @{ kind = 'claude'; pane = $t.address; state = $t.status } }
    'codex' { $work += @{ kind = 'codex'; pane = $t.address; state = $t.status } }
    default {
      $what = ($t.agent ?? 'a shell') -replace '^.*[\\/]', ''
      $work += @{ kind = 'note'; line = "$($t.address): skipped, $what (shells are left alone on Windows)" }
    }
  }
}
foreach ($b in @(claude agents --json 2>$null | ConvertFrom-Json)) {
  if ($b.kind -eq 'background' -and $b.pid) { $work += @{ kind = 'bg'; agent = $b } }
}

$libText = $lib.ToString()
$lines = $work | ForEach-Object -ThrottleLimit 16 -Parallel {
  . ([scriptblock]::Create($using:libText))
  # What the functions above read from this script.
  $dry = $using:dry; $all = $using:all; $jobsPy = $using:jobsPy
  $claudeLatest = $using:claudeLatest; $codexExe = $using:codexExe
  $w = $_
  try {
    switch ($w.kind) {
      'claude' { Restart-Claude $w.pane $w.state }
      'codex' { Restart-Codex $w.pane $w.state }
      'bg' { Respawn-Bg $w.agent }
      'note' { $w.line }
    }
  } catch { "$($w.pane ?? 'bg'): failed, $_" }
} | ForEach-Object { if ($_) { Write-Host $_; $_ } }   # each line as it comes

if (-not $raw) { Write-Report @($lines) }

# The Herdr app's files on Windows, dot-sourced by windows/install.ps1 and
# shell/_tools/herdr/hdupdate.ps1. On the Macs install.sh links them; here they
# are copies (git writes no symlinks on Windows), so a pull never reaches the
# running app on its own: a copy written again is what the app reloads.
#
# What is copied: keys.windows.json as keys.json (the Windows keys), and
# AGENTS.local.md, mods/ and themes/ as they are. herdr-app-copies.json records
# what was last written, so a copy someone changed by hand is told apart from
# one that is only behind the repo. CRLF is ignored and dropped.
#
#   Sync-HerdrApp            update the copies that are only behind the repo;
#                            leave one changed by hand, and name it
#   Sync-HerdrApp -Install   also copy what is missing, and replace one changed
#                            by hand, keeping it beside as <name>.before-dotfiles
#   -Dry                     say what would be done, write nothing
#
# Prints one line per file it acts on.

function Sync-HerdrApp([switch]$Install, [switch]$Dry) {
  $appHome = $env:HERDR_APP_HOME ?? (Join-Path $HOME '.config\herdr-app')
  $repo = $PSScriptRoot
  $copiesFile = Join-Path $env:LOCALAPPDATA 'dotfiles\herdr-app-copies.json'
  $copies = @{}
  if (Test-Path $copiesFile) {
    (Get-Content -Raw $copiesFile | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $copies[$_.Name] = $_.Value }
  }
  $sha = { param([byte[]]$b) -join ([Security.Cryptography.SHA1]::HashData($b) | ForEach-Object { $_.ToString('x2') }) }
  # The leading comma keeps PowerShell from unrolling the array on the way out.
  $lf = { param([string]$path) , [byte[]]([IO.File]::ReadAllBytes($path) | Where-Object { $_ -ne 13 }) }

  $files = [ordered]@{ 'keys.json' = Join-Path $repo 'keys.windows.json'; 'AGENTS.local.md' = Join-Path $repo 'AGENTS.local.md' }
  foreach ($f in Get-ChildItem (Join-Path $repo 'mods'), (Join-Path $repo 'themes') -File -Recurse) {
    $files[([IO.Path]::GetRelativePath($repo, $f.FullName) -replace '\\', '/')] = $f.FullName
  }

  foreach ($rel in $files.Keys) {
    $dest = Join-Path $appHome $rel
    $new = & $lf $files[$rel]
    $action = $null
    if (-not (Test-Path $dest -PathType Leaf)) {
      if (-not $Install) { continue }
      $action = 'installed'
    } else {
      $old = & $lf $dest
      if ([Linq.Enumerable]::SequenceEqual($new, $old)) { if (-not $Dry) { $copies[$rel] = & $sha $new }; continue }
      if ($copies[$rel] -eq (& $sha $old)) { $action = 'reloaded' }
      elseif ($Install) { $action = 'replaced, the old one kept as ' + (Split-Path -Leaf $dest) + '.before-dotfiles' }
      else { "herdr-app: $rel left alone: it differs from the repo, and is not what hdupdate last wrote"; continue }
    }
    if ($Dry) { "herdr-app: $rel would be $action"; continue }
    $null = New-Item -ItemType Directory -Force (Split-Path $dest)
    if ($action -like 'replaced*' -and -not (Test-Path "$dest.before-dotfiles")) { Copy-Item $dest "$dest.before-dotfiles" }
    [IO.File]::WriteAllBytes($dest, $new)
    $copies[$rel] = & $sha $new
    "herdr-app: $rel $action"
  }

  if (-not $Dry) {
    $null = New-Item -ItemType Directory -Force (Split-Path $copiesFile)
    $copies | ConvertTo-Json | Set-Content -Encoding utf8 $copiesFile
  }
}

# codex-limits for Windows: what codex-limits.sh beside it does on the Macs.
# Asks Codex's own app-server (account/rateLimits/read): it signs in as the
# codex CLI does, sends no prompt and spends nothing. Prints the answer's
# result as one line of JSON; nothing, exit 2, when there is no Codex here (the
# mod then leaves its section out); nothing, exit 1, when Codex does not answer
# within 15 seconds.
$codex = (Get-Command codex -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
if (-not $codex) { exit 2 }

$psi = [Diagnostics.ProcessStartInfo]::new($codex, 'app-server')
$psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
$psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
$psi.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
$p = [Diagnostics.Process]::Start($psi)
$null = $p.StandardError.ReadToEndAsync()

# The requests, then stdin held open until the answer is in (the app-server
# quits at end of input).
$p.StandardInput.NewLine = "`n"
$p.StandardInput.WriteLine('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"dotfiles-usage","version":"1"}}}')
$p.StandardInput.WriteLine('{"jsonrpc":"2.0","method":"initialized"}')
$p.StandardInput.WriteLine('{"jsonrpc":"2.0","id":2,"method":"account/rateLimits/read","params":{}}')
$p.StandardInput.Flush()

$end = [DateTime]::UtcNow.AddSeconds(15)
$answer = $null
while (-not $answer -and [DateTime]::UtcNow -lt $end) {
  $read = $p.StandardOutput.ReadLineAsync()
  if (-not $read.Wait($end - [DateTime]::UtcNow) -or $null -eq $read.Result) { break }
  if ($read.Result -match '"id":\s*2\b') { $answer = $read.Result }
}
try { $p.StandardInput.Close() } catch {}
if (-not $p.WaitForExit(2000)) { try { $p.Kill($true) } catch {} }

if (-not $answer) { exit 1 }
$result = ($answer | ConvertFrom-Json).result
if (-not $result) { exit 1 }
$result | ConvertTo-Json -Depth 20 -Compress

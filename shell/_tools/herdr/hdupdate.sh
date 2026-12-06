#!/bin/zsh
# hdupdate: bring every herdr-core pane (the Herdr app's terminals) up to
# date, each by what it runs:
#
#   - a shell with nothing running in it reloads (exec zsh), so it picks up
#     this dotfiles' current functions, aliases and PATH;
#   - Claude Code is updated and restarted on the new version, as ccupdate
#     does (shell/_tools/claude/ccupdate.sh, sourced here), its background
#     sessions (claude --bg) included;
#   - Codex is updated and restarted the same way: /quit, then
#     `codex resume <id>` in the folder the session works in;
#   - anything else (an editor, ssh, a server, a build) is left alone.
#
#   hdupdate [-n] [-a] [--all]
#     -n     skip the updates, only say what would be done
#     -a     restart Claude Code and Codex sessions already on the installed
#            version too, e.g. so they pick up changed hooks or settings
#     --all  every machine this one reaches, not just this one: this one, then
#            each machine in its `hc machine ls` (from the MBP: mini, fox,
#            zeph), each running its own hdupdate with the same flags,
#            hdupdate.ps1 on Windows, all at once, summed up together here. A
#            machine is left out when its hdupdate differs from this one's
#            (pull its dotfiles first), or when it is not connected.
#
# It also has the Herdr app reload what a pull changed in its mods, themes and
# keys.json (see app_links_refresh below).
#
# The rules ccupdate keeps for Claude Code hold for Codex too: a session is
# restarted only when idle, with an empty prompt (the /quit would go out with a
# draft), and never in the pane this runs in. A shell reloads only at an empty
# prompt. All panes go at once.

here=${0:A:h}
source "$here/../claude/ccupdate.sh"

dry=0 all=0 machines=0 raw=0
local_flags=()
for arg; do
  case $arg in
    -n) dry=1 local_flags+=(-n) ;;
    -a) all=1 local_flags+=(-a) ;;
    --all) machines=1 ;;
    --raw) raw=1 ;;   # each line as it comes, no summary: what --all runs
    *) echo "usage: hdupdate [-n] [-a] [--all]" >&2; exit 2 ;;
  esac
done

hc ls --json >/dev/null 2>&1 || { echo "hdupdate: herdr-core is not running" >&2; exit 1; }

# --- Every machine -------------------------------------------------------------

# What a machine's hdupdate is made of, to tell whether it runs this one.
hdupdate_files=(shell/_tools/herdr/hdupdate.sh shell/_tools/claude/ccupdate.sh shell/_tools/claude/statusline-jobs.py)

machine_update() {
  local m=$1 ours theirs out code
  hc exec --on "$m" /bin/sh -c : >/dev/null 2>&1 || { machine_update_windows "$m"; return; }
  ours=$(cd "$here/../../.." && command cat $hdupdate_files | shasum | cut -c1-12)
  theirs=$(hc exec --on "$m" /bin/sh -c "cd .dotfiles && cat $hdupdate_files" 2>/dev/null | shasum | cut -c1-12)
  [ "$ours" = "$theirs" ] ||
    { echo "$m (machine): skipped, its hdupdate differs from this one's: pull its dotfiles first"; return; }
  # hc exec prints what it ran only once it is done, and ends it after 600s.
  out=$(hc exec --on "$m" --timeout 600 /bin/zsh -lc \
    "zsh ~/.dotfiles/shell/_tools/herdr/hdupdate.sh --raw ${local_flags[*]} 2>&1")
  code=$?
  # A pane's line as its address there (mini/t3), any other line under its name.
  print -r -- "$out" | perl -pe "s{^(?=(?:t\\w+|bg)[ :])}{$m/} or s{^(?=.)}{$m: }"
  (( code == 0 )) || echo "$m (machine): hdupdate failed, exit $code"
}

# A machine with no /bin/sh is Windows (zeph): it runs hdupdate.ps1, under the
# same rule. Its checkout may have CRLF, so both sides hash without it.
hdupdate_win_files=(shell/_tools/herdr/hdupdate.ps1 terminal/herdr-app/sync.ps1 shell/_tools/claude/statusline-jobs.py)

machine_update_windows() {
  local m=$1 ours theirs out code
  ours=$(cd "$here/../../.." && command cat $hdupdate_win_files | tr -d '\r' | shasum | cut -c1-12)
  theirs=$(hc exec --on "$m" pwsh -NoProfile -Command "
    \$b = [Collections.Generic.List[byte]]::new()
    foreach (\$f in '${(j:',':)hdupdate_win_files}') {
      \$b.AddRange([byte[]]([IO.File]::ReadAllBytes((Join-Path \$HOME \".dotfiles/\$f\")) | Where-Object { \$_ -ne 13 }))
    }
    (-join ([Security.Cryptography.SHA1]::HashData(\$b.ToArray()) | ForEach-Object { \$_.ToString('x2') })).Substring(0, 12)
  " 2>/dev/null | tr -d '\r\n')
  if [ -z "$theirs" ]; then
    echo "$m (machine): skipped, no /bin/sh and no pwsh to run hdupdate with"; return
  fi
  [ "$ours" = "$theirs" ] ||
    { echo "$m (machine): skipped, its hdupdate differs from this one's: pull its dotfiles first"; return; }
  out=$(hc exec --on "$m" --timeout 600 pwsh -NoProfile -Command \
    "& (Join-Path \$HOME '.dotfiles/shell/_tools/herdr/hdupdate.ps1') --raw ${local_flags[*]} 2>&1" | tr -d '\r')
  code=$?
  print -r -- "$out" | perl -pe "s{^(?=(?:t\\w+|bg)[ :])}{$m/} or s{^(?=.)}{$m: }"
  (( code == 0 )) || echo "$m (machine): hdupdate failed, exit $code"
}

if (( machines )); then
  {
    zsh "$0:A" --raw $local_flags 2>&1 &
    for line in ${(f)"$(hc machine ls --json | jq -r '.machines[] | "\(.name) \(.state)"')"}; do
      if [ "${line#* }" = connected ]; then
        machine_update "${line%% *}" &
      else
        echo "${line%% *} (machine): skipped, ${line#* }"
      fi
    done
    wait
  } | update_report
  exit
fi

if (( ! dry )); then
  claude update || echo "hdupdate: Claude Code did not update, restarting onto the version installed" >&2
  if whence -p codex >/dev/null; then
    codex update || echo "hdupdate: Codex did not update, restarting onto the version installed" >&2
  fi
fi

claude_latest=$(readlink -f "$(whence -p claude)")
claude_latest=${claude_latest:t}
echo "installed Claude Code: $claude_latest"

# The standalone install keeps each Codex release in a folder named after it,
# .../releases/<version>-<target>/bin/codex; a running session's binary says
# which one it is on.
codex_version() {
  local exe=$1
  exe=${exe:h:h:t}
  print -r -- ${exe%%-*}
}
if whence -p codex >/dev/null; then
  codex_latest=$(codex_version "$(readlink -f "$(whence -p codex)")")
  echo "installed Codex: $codex_latest"
fi


# --- Shells --------------------------------------------------------------------

# The prompt (powerlevel10k's, two lines) is empty when its last "❯" line has
# nothing typed after it, the right prompt's closing "─╯" aside.
shell_prompt_is_empty() {
  pane_screen "$1" |
    awk '/^❯/ { last = $0 }
         END { if (last == "") exit 1
               sub(/^❯/, "", last); gsub(/[─╯[:space:]]/, "", last)
               exit last != "" }'
}

shell_reload_pane() {
  local pane=$1 info argv0 cmd
  info=$(hc get "$pane" --json 2>/dev/null)
  # The shell alone in the foreground: nothing started from it is running.
  [ "$(jq '.foreground.pid == .pid' <<<"$info")" = true ] ||
    { echo "$pane: skipped, $(jq -r '.foreground.argv[0] // "something" | split("/") | last' <<<"$info") running"; return; }
  # Nor in the background: exec would take its jobs (cmd &) down with it.
  pgrep -qP "$(jq -r .pid <<<"$info")" &&
    { echo "$pane: skipped, the shell has jobs running in the background"; return; }
  argv0=$(jq -r '.foreground.argv[0] // "" | split("/") | last | ltrimstr("-")' <<<"$info")
  [ "$argv0" = zsh ] || { echo "$pane: skipped, a $argv0 shell"; return; }
  shell_prompt_is_empty "$pane" || { echo "$pane: skipped, prompt has a draft"; return; }

  # A login shell ("-zsh", or "zsh -l") stays one.
  cmd="exec zsh"
  [ "$(jq '.foreground.argv | (.[0] | startswith("-")) or index("-l") != null' <<<"$info")" = true ] && cmd="exec zsh -l"
  if (( dry )); then
    echo "$pane: would reload the shell"
  else
    hc send "$pane" "$cmd" >/dev/null && echo "$pane: shell reloaded"
  fi
}

# --- Codex ---------------------------------------------------------------------

codex_pid() { fg_pid "$1" codex; }

# A running session holds ~/.codex/thread-writer-locks/<thread id>.lock for each
# thread it writes, its subagents' too; the session is the one no other thread
# spawned. It takes the lock on its first write only, though: a session just
# resumed has none yet. Then the id it was resumed with will do.
codex_thread() {
  local pid=$1 t
  local -a threads
  threads=(${${(f)"$(lsof -p "$pid" -Fn 2>/dev/null | sed -n 's|^n.*/thread-writer-locks/\([0-9a-f-]*\)\.lock$|\1|p')"}})
  for t in $threads; do
    [ -n "$(sqlite3 ~/.codex/state_5.sqlite "select 1 from thread_spawn_edges where child_thread_id = '$t'" 2>/dev/null)" ] ||
      { print -r -- $t; return; }
  done
}

codex_session() {
  local pane=$1 pid=$2 id
  id=$(codex_thread "$pid")
  [ -n "$id" ] || id=$(ps -o args= -p "$pid" | awk '{ for (i = 1; i < NF; i++) if ($i == "resume") { print $(i + 1); exit } }')
  [[ $id =~ '^[0-9a-f]{8}-[0-9a-f-]{27}$' ]] && print -r -- $id
}

# Codex shows a dimmed placeholder ("Ask Codex to do anything") in an empty
# prompt, typed text is not dimmed; its animated background of braille dots
# runs through the line too. So: the first character after "›" that is neither
# a space nor one of those dots is either dimmed (empty) or not (a draft).
codex_prompt_is_empty() {
  pane_screen_ansi "$1" | grep -a '›' | tail -1 |
    perl -CS -e '
      $_ = <STDIN>; exit 1 unless defined && s/^.*?\x{203A}//;
      my $dim = 0;
      while (/\G(?:\e\[([0-9;]*)m|([\s\x{2800}-\x{28FF}])|(.))/gc) {
        if (defined $1) {
          my @p = split /;/, ($1 eq "" ? "0" : $1);
          while (@p) {
            my $x = shift @p;
            if ($x == 38 || $x == 48) { my $m = shift @p; splice @p, 0, ($m == 5 ? 1 : 3) }
            elsif ($x == 0 || $x == 22) { $dim = 0 }
            elsif ($x == 2) { $dim = 1 }
          }
        } elsif (defined $3) { exit($dim ? 0 : 1) }
      }
      exit 0'
}

codex_restart_pane() {
  local line=$1 pane state pid id cwd version label i
  local -a args argv
  pane=${line%% *} state=${line#* }
  [ "$pane" = "$HC_TERMINAL_ID" ] && { echo "$pane: skipped, this pane"; return; }

  pid=$(codex_pid "$pane")
  [ -n "$pid" ] || { echo "$pane: skipped, no Codex process found"; return; }
  version=$(codex_version "$(lsof -a -p "$pid" -d txt -Fn 2>/dev/null | sed -n 's/^n//p' | head -1)")
  id=$(codex_session "$pane" "$pid")
  label="$pane (codex${id:+ ${id[1,8]}})"

  (( all )) || [ "$version" != "$codex_latest" ] || { echo "$label: already on $version"; return; }
  [[ $state == (idle|done) ]] || { echo "$label: skipped, working (herdr-core: $state)"; return; }
  codex_prompt_is_empty "$pane" || { echo "$label: skipped, prompt has a draft"; return; }

  # The folder the session works in, as Codex recorded it; else the process's.
  [ -n "$id" ] && cwd=$(sqlite3 ~/.codex/state_5.sqlite "select cwd from threads where id = '$id'" 2>/dev/null)
  [ -d "$cwd" ] || cwd=$(lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')

  # Keep the options it was started with; a prompt or a resume/fork is dropped.
  args=()
  argv=("${(@f)$(fg_args "$pane")}")
  for (( i = 1; i <= ${#argv}; i++ )); do
    case ${argv[i]} in
      resume|fork|--last) [ "${argv[i]}" = --last ] || (( i++ )) ;;
      -m|--model|-c|--config|-p|--profile|-s|--sandbox|-a|--ask-for-approval|-C|--cd|--enable|--disable|-i|--image|--add-dir|--local-provider)
        args+=("${argv[i]}" "${argv[i+1]}"); (( i++ )) ;;
      -*) args+=("${argv[i]}") ;;
      *) ;;
    esac
  done

  if (( dry )); then
    echo "$label: would restart $version -> $codex_latest in ${cwd/#$HOME/~}"
    return
  fi

  hc send "$pane" "/quit" >/dev/null
  wait_until "! kill -0 $pid 2>/dev/null" || { echo "$label: did not exit, left as it was"; return; }

  # A session with nothing sent yet has nothing to resume: it starts afresh.
  hc send "$pane" "(cd ${(q)cwd} && codex ${id:+resume }${(j: :)${(@q)args}} $id)" >/dev/null
  # Back once a Codex on the installed version runs in the pane.
  if wait_until '[ "$(codex_version "$(lsof -a -p "$(codex_pid $pane)" -d txt -Fn 2>/dev/null | sed -n "s/^n//p" | head -1)")" = "$codex_latest" ]'; then
    # Codex asks again at every start while ~/.codex/hooks.json has hooks
    # nobody trusted yet; that answer is the user's.
    sleep 2
    if pane_screen "$pane" | grep -q 'Hooks need review'; then
      echo "$label: restarted $version -> $codex_latest, waiting on its hooks review"
    else
      echo "$label: restarted $version -> $codex_latest"
    fi
  else
    echo "$label: exited but did not come back${id:+; resume it with: codex resume $id}" >&2
  fi
}

# --- The Herdr app -------------------------------------------------------------

# The app reloads a mod, theme or keys.json when a file in its folder changes,
# but terminal/herdr-app/install.sh links those into this repo: a pull changes
# what a link points to, never the link, so the running app kept the old mod.
# A link older than its target is made again, which the app does see.
app_links_refresh() {
  zmodload -F zsh/stat b:zstat
  local app=${HERDR_APP_HOME:-$HOME/.config/herdr-app} repo=${here:h:h:h}/terminal/herdr-app
  local link target
  for link in $app/**/*(N@); do
    target=$(readlink "$link")
    [[ $target == $repo/* && -e $target ]] || continue
    (( $(zstat +mtime "$target") > $(zstat -L +mtime "$link") )) || continue
    if (( dry )); then
      echo "herdr-app: ${link#$app/} would be reloaded"
    else
      ln -sfn "$target" "$link" && echo "herdr-app: ${link#$app/} reloaded"
    fi
  done
}

# --- All panes -----------------------------------------------------------------

panes=("${(@f)$(hc_terminals)}")
{
  app_links_refresh
  for line in "${panes[@]}"; do
    [ -n "$line" ] || continue
    pane=${line%% *} rest=${line#* }
    agent=${rest%% *} state=${rest#* }
    case $agent in
      claude-code) claude_restart_pane "$pane $state" & ;;
      codex) codex_restart_pane "$pane $state" & ;;
      zsh|bash|sh|-) [ "$pane" = "$HC_TERMINAL_ID" ] || shell_reload_pane "$pane" & ;;
      *) echo "$pane ($agent): skipped, $agent running" ;;
    esac
  done
  claude_respawn_all_bg
  wait
} 2>&1 | if (( raw )); then command cat; else update_report; fi

#!/bin/zsh
# ccupdate: update Claude Code, then restart every idle Claude Code session in
# herdr-core (the Herdr app's terminals) onto the new version, so none of them needs "restart to update". Each
# one is /exit-ed in its pane and resumed there with `claude --resume <id>`, in
# the folder it was in at the time (its worktree, if it had moved into one).
# The panes go all at once, not one after another.
#
#   ccupdate [-n] [-a]
#     -n  skip the update, only say what would be restarted
#     -a  restart sessions already on the installed version too, e.g. so they
#         pick up hooks changed in ~/.claude/settings.json
#
# A session is left alone when it is already on the installed version (unless
# -a), when herdr-core or Claude Code says it is not idle (a shell it started in the
# background counts: exiting would kill it), when its prompt holds a
# draft (the /exit would be sent along with it), when a /loop is waiting or a
# cron job is due within 3 minutes (neither comes back on resume), or when it
# is the pane this runs in. A session with cron jobs is restarted, and once
# back it is asked to make them again, as they were. A session in a worktree keeps it: ccupdate answers "Keep worktree"
# on the way out. Background sessions (claude --bg) are respawned too.
#
# hdupdate (shell/_tools/herdr/hdupdate.sh) sources this file for its Claude
# Code panes, and hdsessions.sh there for hdsave and hdrestore; sourced, it only
# defines the functions.
#
# The session id comes from Claude Code's own ~/.claude/sessions/<pid>.json,
# not from herdr: herdr's agent_session can lag behind a pane that resumed or
# switched sessions, and resuming that id brings back the wrong conversation.
#
# Panes are herdr-core terminals, through `hc`, on this machine only: `hc ls`
# lists other machines' too (mini/t3), but their sessions live there.

ccupdate_dir=${${(%):-%x}:A:h}

# This machine's terminals: "<address> <program> <status>", "-" for none.
# What these scripts type goes in as typed. Sent from inside a terminal, hc wraps
# text for a pane that ran an agent in <hc from="t5">…</hc>: /exit then reaches
# Claude Code as a message, not a command, and a shell gets a parse error.
# Without a caller (no HC_TERMINAL_ID) it adds no tag.
hc_send() { env -u HC_TERMINAL_ID hc send "$@"; }

hc_terminals() {
  hc ls --json 2>/dev/null | jq -r '.terminals[] | select(.address | contains("/") | not)
    | "\(.address) \(.agent // "-") \(.status // "-")"'
}

# The screen as text, and with its colours: `hc read` has no colours, but a
# viewer that only watches gets the whole screen repainted, styles and all,
# and never types or resizes.
pane_screen() { hc read "$1" 2>/dev/null; }
pane_screen_ansi() {
  perl -e 'alarm 1; exec @ARGV' hc attach --observe "$1" </dev/null 2>/dev/null | perl -pe 's/\r//g'
}

# The program in the foreground, when it is <name>: its pid, or its arguments.
fg_pid() {
  hc get "$1" --json 2>/dev/null |
    jq -r --arg n "$2" 'select(.foreground.argv[0] // "" | split("/") | last == $n) | .foreground.pid'
}
fg_args() {
  hc get "$1" --json 2>/dev/null | jq -r '(.foreground.argv // [])[1:][]'
}

# The prompt is empty when the line after the last "❯" is the box's bottom rule
# (one line, no more) and holds nothing typed: Claude Code may show a
# suggestion of its own there, dimmed, which /exit replaces as typing does;
# typed text is not dimmed. So: the first non-blank character after "❯" is
# either dimmed or missing (empty), or not (a draft).
prompt_is_empty() {
  pane_screen_ansi "$1" |
    perl -CS -e '
      my @l = <STDIN>; my $i;
      for (0 .. $#l) { $i = $_ if $l[$_] =~ /^(?:\e\[[0-9;]*m)*\x{276F}/ }
      exit 1 unless defined $i;
      (my $next = $l[$i + 1] // "") =~ s/\e\[[0-9;]*m//g;
      exit 1 unless $next =~ /^\x{2500}/;
      $_ = $l[$i]; s/^.*?\x{276F}//;
      my $dim = 0;
      while (/\G(?:\e\[([0-9;]*)m|(\s)|(.))/gc) {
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

# The prompt (powerlevel10k's, two lines) is empty when its last "❯" line has
# nothing typed after it, the right prompt's closing "─╯" aside.
shell_prompt_is_empty() {
  pane_screen "$1" |
    awk '/^❯/ { last = $0 }
         END { if (last == "") exit 1
               sub(/^❯/, "", last); gsub(/[─╯[:space:]]/, "", last)
               exit last != "" }'
}

# /exit in a worktree session opens "Exiting worktree session" with the cursor
# on "1. Keep worktree"; only then is Enter safe to send.
keep_worktree_asked() {
  pane_screen "$1" | grep -q '❯ 1\. Keep worktree'
}

# /exit in a session with cron jobs (CronCreate) opens "Background work is
# running" with the cursor on "1. Exit and stop tasks". Stopping them loses
# them: they live in the process only, and `claude --resume` does not bring
# them back (the Infra session's hourly check, 24/11). So ccupdate takes them
# from the transcript first, and has the session make them again once back.
stop_tasks_asked() {
  pane_screen "$1" | grep -q '❯ 1\. Exit and stop tasks'
}

# What a session has scheduled, from its transcript: "<loop> <cron> <jobs>",
# as statusline-jobs.py prints it.
# With --jobs, the cron jobs themselves, as JSON.
claude_scheduled() {
  python3 -I "$ccupdate_dir/statusline-jobs.py" \
    "$1" "$(jq -r '.startedAt // 0' "$2")" "${@:3}" 2>/dev/null
}

claude_pid() { fg_pid "$1" claude; }

wait_until() {
  local i
  for i in {1..30}; do
    eval "$1" && return 0
    sleep 0.5
  done
  return 1
}

# Where a session is now, not where it started: sessions.json keeps the
# launch folder, but a session that went into a worktree (or cd-ed) has
# moved on, and resuming in the launch folder would put it back on the main
# checkout. The transcript's last entry has the current folder, but only once
# this process has written one; before that (just resumed, nothing sent yet)
# the process's own folder is the one it was resumed in.
claude_cwd() {
  local pid=$1 reg=$2 id=$3 cwd started now
  local -a transcript
  cwd=$(lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')
  [ -d "$cwd" ] || cwd=$(jq -r .cwd "$reg")
  transcript=(~/.claude/projects/*/$id.jsonl(N[1]))
  if (( ${#transcript} )); then
    started=$(jq -r '.startedAt / 1000 | floor' "$reg")
    now=$(tail -n 200 "$transcript" | jq -r --argjson started "$started" '
      select(.cwd and .timestamp)
      | select((.timestamp | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) >= $started)
      | .cwd' 2>/dev/null | tail -1)
    [ -n "$now" ] && [ -d "$now" ] && cwd=$now
  fi
  print -r -- "$cwd"
}

# The flags a pane's session was started with, minus the resume/continue ones,
# one a line.
claude_args() {
  # Not named argv: in zsh that is $1 and on.
  local i
  local -a words
  words=("${(@f)$(fg_args "$1")}")
  for (( i = 1; i <= ${#words}; i++ )); do
    case ${words[i]} in
      -c|--continue|'') ;;
      -r|--resume) [[ ${words[i+1]} == -* ]] || (( i++ )) ;;
      --resume=*) ;;
      *) print -r -- "${words[i]}" ;;
    esac
  done
}

# One pane, start to end. Each runs in the background, all at once: the slow
# part is waiting for a session to exit and come back, and the sessions do not
# wait on each other.
claude_restart_pane() {
  local line=$1 pane state pid reg id cwd transcript version name label i crons=
  local -a args
  pane=${line%% *} state=${line#* }
  [ "$pane" = "$HC_TERMINAL_ID" ] && { echo "$pane: skipped, this pane"; return; }

  pid=$(claude_pid "$pane")
  reg=~/.claude/sessions/$pid.json
  [ -n "$pid" ] && [ -f "$reg" ] || { echo "$pane: skipped, no Claude Code session found"; return; }

  id=$(jq -r .sessionId "$reg")
  cwd=$(claude_cwd "$pid" "$reg" "$id")
  transcript=(~/.claude/projects/*/$id.jsonl(N[1]))
  version=$(jq -r .version "$reg")
  name=$(jq -r '.name // .sessionId' "$reg")
  label="$pane ($name)"

  (( all )) || [ "$version" != "$claude_latest" ] || { echo "$label: already on $version"; return; }
  # Claude Code says "shell" while a shell it started in the background still
  # runs (a monitor, a dev server); exiting would kill it, -a or not.
  [ "$(jq -r .status "$reg")" = shell ] &&
    { echo "$label: skipped, a background shell is still running"; return; }
  # Its own check too, as the status line's: any command Claude Code runs (a
  # Bash call in the background, a Monitor) is a child sourcing its shell
  # snapshot.
  pgrep -qP "$pid" -f shell-snapshots &&
    { echo "$label: skipped, a command it started is still running"; return; }
  # herdr-core says "done" for a session that finished a turn nobody has looked at
  # yet: as idle as "idle".
  local cc_status=$(jq -r .status "$reg")
  [[ $state == (idle|done) && $cc_status == idle ]] ||
    { echo "$label: skipped, working (herdr-core: $state, Claude Code: $cc_status)"; return; }
  # Neither a /loop's next wakeup nor a cron job comes back on resume.
  if (( ${#transcript} )); then
    local loop cron jobs
    read -r loop cron jobs < <(claude_scheduled "$transcript" "$reg")
    (( loop )) && { echo "$label: skipped, a /loop is waiting"; return; }
    (( jobs && cron && cron - EPOCHSECONDS < 180 )) &&
      { echo "$label: skipped, a cron job of its own runs in under 3 minutes"; return; }
    (( jobs )) && crons=$(claude_scheduled "$transcript" "$reg" --jobs)
    [[ $crons == '['*']' && $crons != '[]' ]] || crons=''
  fi
  prompt_is_empty "$pane" || { echo "$label: skipped, prompt has a draft"; return; }

  args=(${(f)"$(claude_args "$pane")"})

  if (( dry )); then
    echo "$label: would restart $version -> $claude_latest in ${cwd/#$HOME/~}${crons:+, then have it make its $(jq length <<<"$crons") cron job(s) again}"
    return
  fi

  hc_send "$pane" "/exit" >/dev/null
  # On the way out a session may ask to stop its cron jobs (yes, when we have
  # them to make again), then, in a worktree, whether to keep it (keep it);
  # each with the cursor on that answer. Cron jobs not in hand: Esc, it stays.
  for i in 1 2; do
    wait_until "! kill -0 $pid 2>/dev/null || stop_tasks_asked $pane || keep_worktree_asked $pane" || break
    kill -0 $pid 2>/dev/null || break
    if stop_tasks_asked "$pane" && [ -z "$crons" ]; then
      hc keys "$pane" esc >/dev/null
      sleep 1
      if stop_tasks_asked "$pane"; then
        echo "$label: skipped, it has cron jobs ccupdate could not read, and still asks whether to stop them: answer it by hand"
      else
        echo "$label: skipped, it has cron jobs ccupdate could not read"
      fi
      return
    fi
    hc keys "$pane" enter >/dev/null
    sleep 1
  done
  wait_until "! kill -0 $pid 2>/dev/null" || { echo "$label: did not exit, left as it was"; return; }

  # A subshell, so the pane's shell stays in its own folder.
  hc_send "$pane" "(cd ${(q)cwd} && claude ${(j: :)${(@q)args}} --resume $id)" >/dev/null
  if wait_until '[ "$(jq -r .sessionId ~/.claude/sessions/$(claude_pid $pane).json 2>/dev/null)" = "$id" ]'; then
    if [ -z "$crons" ]; then
      echo "$label: restarted $version -> $claude_latest"
    elif wait_until "prompt_is_empty $pane" &&
      hc_send "$pane" "ccupdate restarted this session onto Claude Code $claude_latest, which stopped its cron jobs. Run CronList; then, with CronCreate, make again each job below that it does not list, with the same cron, prompt and recurring, and nothing else; then say in one line what is scheduled. Jobs: $(jq -c . <<<"$crons")" >/dev/null; then
      echo "$label: restarted $version -> $claude_latest, asked to make its $(jq length <<<"$crons") cron job(s) again"
    else
      echo "$label: restarted $version -> $claude_latest, but its cron jobs could not be asked for again: they are stopped" >&2
    fi
  else
    echo "$label: exited but did not come back; resume it with: claude --resume $id" >&2
  fi
}

# Background sessions (claude --bg, `claude agents`) run under Claude Code's
# daemon, not in a pane: `claude respawn <id>` restarts one on the installed
# version, the conversation kept. The same rules as for the panes.
claude_respawn_bg() {
  local id=$1 pid=$2 name=$3 reg version label loop jobs
  local -a transcript
  reg=~/.claude/sessions/$pid.json
  [ -f "$reg" ] || return
  version=$(jq -r .version "$reg")
  label="bg $id ($name)"
  (( all )) || [ "$version" != "$claude_latest" ] || { echo "$label: already on $version"; return; }
  [ "$(jq -r .status "$reg")" = shell ] &&
    { echo "$label: skipped, a background shell is still running"; return; }
  [ "$(jq -r .status "$reg")" = idle ] || { echo "$label: skipped, working"; return; }
  transcript=(~/.claude/projects/*/$(jq -r .sessionId "$reg").jsonl(N[1]))
  if (( ${#transcript} )); then
    read -r loop _ jobs < <(claude_scheduled "$transcript" "$reg")
    (( loop )) && { echo "$label: skipped, a /loop is waiting"; return; }
    (( jobs )) && { echo "$label: skipped, it has cron jobs: a respawn would lose them"; return; }
  fi
  if (( dry )); then
    echo "$label: would respawn $version -> $claude_latest"
  elif claude respawn "$id" >/dev/null 2>&1; then
    echo "$label: respawned $version -> $claude_latest"
  else
    echo "$label: respawn failed; try: claude respawn $id" >&2
  fi
}

# Every background session, each in the background; the caller waits.
claude_respawn_all_bg() {
  local line
  local -a bgs
  bgs=("${(@f)$(claude agents --json 2>/dev/null |
    jq -r '.[] | select(.kind == "background" and .pid) | "\(.id) \(.pid) \(.name // .id)"')}")
  for line in "${bgs[@]}"; do
    [ -n "$line" ] || continue
    claude_respawn_bg ${line%% *} ${${line#* }%% *} "${line#* * }" &
  done
}

# Passes each "<what>: <outcome>" line through as it comes, then sums them up:
# what was restarted, and every session left alone and why. Shells left alone
# (an editor, ssh, a draft) are only counted.
update_report() {
  local line
  local -a done skipped shells failed
  local same=0 would=0
  while IFS= read -r line; do
    print -r -- "$line"
    case $line in
      *"could not be asked"*) failed+=("$line") ;;
      *": restarted "*|*": respawned "*|*": shell reloaded") done+=("$line") ;;
      *": would "*) (( would++ )) ;;
      *": already on "*) (( same++ )) ;;
      *" ("*"): skipped, "*|"bg "*": skipped, "*) skipped+=("$line") ;;
      *": skipped, "*) shells+=("$line") ;;
      *": did not "*|*"did not come back"*|*" failed"*) failed+=("$line") ;;
    esac
  done
  print
  print -P "%B── summary ──%b"
  (( ${#done} )) && print -P "%F{green}restarted (${#done}):%f" && printf '  %s\n' "${done[@]}"
  (( would )) && print -P "%F{green}would restart or reload: $would%f"
  (( same )) && print -P "%F{8}already up to date: $same%f"
  (( ${#skipped} )) && print -P "%F{yellow}%BSKIPPED (${#skipped}):%b%f" &&
    printf '  ⚠ %s\n' "${skipped[@]/: skipped, / — }"
  (( ${#shells} )) && print -P "%F{8}shells left alone: ${#shells}%f"
  (( ${#failed} )) && print -P "%F{red}%BFAILED (${#failed}):%b%f" && printf '  ✗ %s\n' "${failed[@]}"
  (( ${#done} + would + same + ${#skipped} + ${#failed} )) || print "nothing to do"
}

[[ $ZSH_EVAL_CONTEXT == toplevel ]] || return 0

dry=0 all=0
for arg; do
  case $arg in
    -n) dry=1 ;;
    -a) all=1 ;;
    *) echo "usage: ccupdate [-n] [-a]" >&2; exit 2 ;;
  esac
done

(( dry )) || claude update || exit 1

claude_latest=$(readlink -f "$(whence -p claude)")
claude_latest=${claude_latest:t}
echo "installed Claude Code: $claude_latest"

# An array rather than a pipe into the loop, so nothing in it reads the list.
# Without herdr-core only the background sessions below.
panes=()
if hc ls --json >/dev/null 2>&1; then
  panes=("${(@f)$(hc_terminals | awk '$2 == "claude-code" { print $1, $3 }')}")
else
  echo "herdr-core is not running: no panes to restart"
fi
{
  for line in "${panes[@]}"; do
    [ -n "$line" ] || continue
    claude_restart_pane "$line" &
  done
  claude_respawn_all_bg
  wait
} 2>&1 | update_report

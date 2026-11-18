#!/bin/zsh
# ccupdate: update Claude Code, then restart every idle Claude Code session in
# herdr onto the new version, so none of them needs "restart to update". Each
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
# -a), when herdr or Claude Code says it is not idle (a shell it started in the
# background counts: exiting would kill it), when its prompt holds a
# draft (the /exit would be sent along with it), or when it is the pane this
# runs in. A session in a worktree keeps it: ccupdate answers "Keep worktree"
# on the way out. Background sessions (claude --bg) are respawned too.
#
# hdupdate (shell/_tools/herdr/hdupdate.sh) sources this file for its Claude
# Code panes; sourced, it only defines the functions.
#
# The session id comes from Claude Code's own ~/.claude/sessions/<pid>.json,
# not from herdr: herdr's agent_session can lag behind a pane that resumed or
# switched sessions, and resuming that id brings back the wrong conversation.

# The prompt is empty when the line after the last "❯" is the box's bottom rule.
prompt_is_empty() {
  "$herdr" pane read --source visible "$1" 2>/dev/null |
    awk '/^❯/ { prompt = $0; getline next_line; last = prompt "\n" next_line }
         END { split(last, l, "\n"); exit !(l[1] ~ /^❯[[:space:]]*$/ && l[2] ~ /^─/) }'
}

# /exit in a worktree session opens "Exiting worktree session" with the cursor
# on "1. Keep worktree"; only then is Enter safe to send.
keep_worktree_asked() {
  "$herdr" pane read --source visible "$1" 2>/dev/null | grep -q '❯ 1\. Keep worktree'
}

# /exit in a session with cron jobs (CronCreate) opens "Background work is
# running" with the cursor on "1. Exit and stop tasks". Stopping them is fine:
# `claude --resume` brings a session's cron jobs back. A shell in the background
# would be listed there too, but such a session is skipped before the /exit.
stop_tasks_asked() {
  "$herdr" pane read --source visible "$1" 2>/dev/null | grep -q '❯ 1\. Exit and stop tasks'
}

claude_pid() {
  "$herdr" pane process-info --pane "$1" |
    jq -r '.result.process_info.foreground_processes[] | select(.argv0 == "claude") | .pid' | head -1
}

wait_until() {
  local i
  for i in {1..30}; do
    eval "$1" && return 0
    sleep 0.5
  done
  return 1
}

# One pane, start to end. Each runs in the background, all at once: the slow
# part is waiting for a session to exit and come back, and the sessions do not
# wait on each other.
claude_restart_pane() {
  local line=$1 pane state pid reg id cwd transcript started now version name label i
  local -a args argv
  pane=${line%% *} state=${line#* }
  [ "$pane" = "$HERDR_PANE_ID" ] && { echo "$pane: skipped, this pane"; return; }

  pid=$(claude_pid "$pane")
  reg=~/.claude/sessions/$pid.json
  [ -n "$pid" ] && [ -f "$reg" ] || { echo "$pane: skipped, no Claude Code session found"; return; }

  id=$(jq -r .sessionId "$reg")
  # Where the session is now, not where it started: sessions.json keeps the
  # launch folder, but a session that went into a worktree (or cd-ed) has
  # moved on, and resuming in the launch folder would put it back on the main
  # checkout. The transcript's last entry has the current folder, but only once
  # this process has written one; before that (just resumed, nothing sent yet)
  # the process's own folder is the one it was resumed in.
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
  [ "$state" = idle ] && [ "$(jq -r .status "$reg")" = idle ] ||
    { echo "$label: skipped, working"; return; }
  # Unlike its cron jobs, a /loop's next wakeup does not come back on resume.
  if (( ${#transcript} )); then
    local loop
    read -r loop _ < <(python3 -I ~/.dotfiles/shell/_tools/claude/statusline-jobs.py \
      "$transcript" "$(jq -r '.startedAt // 0' "$reg")" 2>/dev/null)
    (( loop )) && { echo "$label: skipped, a /loop is waiting"; return; }
  fi
  prompt_is_empty "$pane" || { echo "$label: skipped, prompt has a draft"; return; }

  # Keep the flags it was started with, minus the resume/continue ones.
  args=()
  argv=("${(@f)$("$herdr" pane process-info --pane "$pane" |
    jq -r --argjson pid "$pid" '.result.process_info.foreground_processes[] | select(.pid == $pid) | (.argv // [])[1:][]')}")
  for (( i = 1; i <= ${#argv}; i++ )); do
    case ${argv[i]} in
      -c|--continue|'') ;;
      -r|--resume) [[ ${argv[i+1]} == -* ]] || (( i++ )) ;;
      --resume=*) ;;
      *) args+=("${argv[i]}") ;;
    esac
  done

  if (( dry )); then
    echo "$label: would restart $version -> $claude_latest in ${cwd/#$HOME/~}"
    return
  fi

  "$herdr" pane run "$pane" "/exit" >/dev/null
  # On the way out a session may ask to stop its cron jobs (yes), then, in a
  # worktree, whether to keep it (keep it); each with the cursor on the answer.
  for i in 1 2; do
    wait_until "! kill -0 $pid 2>/dev/null || stop_tasks_asked $pane || keep_worktree_asked $pane" || break
    kill -0 $pid 2>/dev/null || break
    "$herdr" pane send-keys "$pane" enter >/dev/null
    sleep 1
  done
  wait_until "! kill -0 $pid 2>/dev/null" || { echo "$label: did not exit, left as it was"; return; }

  # A subshell, so the pane's shell stays in its own folder.
  "$herdr" pane run "$pane" "(cd ${(q)cwd} && claude ${(j: :)${(@q)args}} --resume $id)" >/dev/null
  if wait_until '[ "$(jq -r .sessionId ~/.claude/sessions/$(claude_pid $pane).json 2>/dev/null)" = "$id" ]'; then
    echo "$label: restarted $version -> $claude_latest"
  else
    echo "$label: exited but did not come back; resume it with: claude --resume $id" >&2
  fi
}

# Background sessions (claude --bg, `claude agents`) run under Claude Code's
# daemon, not in a pane: `claude respawn <id>` restarts one on the installed
# version, the conversation kept. The same rules as for the panes.
claude_respawn_bg() {
  local id=$1 pid=$2 name=$3 reg version label
  reg=~/.claude/sessions/$pid.json
  [ -f "$reg" ] || return
  version=$(jq -r .version "$reg")
  label="bg $id ($name)"
  (( all )) || [ "$version" != "$claude_latest" ] || { echo "$label: already on $version"; return; }
  [ "$(jq -r .status "$reg")" = shell ] &&
    { echo "$label: skipped, a background shell is still running"; return; }
  [ "$(jq -r .status "$reg")" = idle ] || { echo "$label: skipped, working"; return; }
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

[[ $ZSH_EVAL_CONTEXT == toplevel ]] || return 0

dry=0 all=0
for arg; do
  case $arg in
    -n) dry=1 ;;
    -a) all=1 ;;
    *) echo "usage: ccupdate [-n] [-a]" >&2; exit 2 ;;
  esac
done

herdr=${HERDR_BIN_PATH:-$(whence -p herdr)}

(( dry )) || claude update || exit 1

claude_latest=$(readlink -f "$(whence -p claude)")
claude_latest=${claude_latest:t}
echo "installed Claude Code: $claude_latest"

# An array rather than a pipe into the loop, so nothing in it reads the list.
# Outside herdr only the background sessions below.
panes=()
if [ -n "$HERDR_SOCKET_PATH" ]; then
  panes=("${(@f)$("$herdr" pane list | jq -r '.result.panes[] | select(.agent == "claude") | "\(.pane_id) \(.agent_status)"')}")
else
  echo "not inside herdr: its panes are left alone"
fi
for line in "${panes[@]}"; do
  [ -n "$line" ] || continue
  claude_restart_pane "$line" &
done

claude_respawn_all_bg
wait

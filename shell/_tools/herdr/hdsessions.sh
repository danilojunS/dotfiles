#!/bin/zsh
# hdsave and hdrestore: bring the Claude Code sessions back after a reboot.
#
# The Herdr app brings its spaces, tabs and splits back by itself, each terminal
# under the same address (t6), but as an empty shell in its last folder: what
# ran there is never run again. So hdsave writes down which session each
# terminal has, and hdrestore resumes each in its own terminal.
#
#   hdsave            before a reboot: save, and say what a reboot would lose
#     --auto          the same unattended: nothing printed, and dropped when a
#                     session ended meanwhile, as a shutdown under way does to
#                     them all. The Herdr app runs it as it quits (the usage
#                     mod's close()), and launchd every 30 minutes
#                     (terminal/herdr-app/install.sh), for a power cut.
#                     Also dropped while a boot's restore is still to come, so
#                     its few sessions do not stand in for the ones before.
#   hdrestore [-n] [file]
#                     after it, once Herdr is open: resume every session saved
#     -n     only say what would be resumed
#     file   that save, not the last one from before this boot
#     --auto the Herdr app's, as it opens (the usage mod's init()): once a boot,
#            waits up to 7 minutes for Herdr and for each shell's prompt (the
#            first may be asking for the ssh passphrase, the others waiting on
#            it), prints one line for a notification, the rest to restore.log
#
# One save per boot, in ~/.local/state/herdr-sessions/<boot id>.json: a save
# made after a reboot, with the sessions not back yet, leaves the good one be.
#
# hdrestore types only into a terminal whose shell is alone at an empty prompt,
# and leaves out a session already running, so running it twice does no harm.
# What a session had going dies with its process: cron jobs, a /loop, commands
# in the background. hdsave keeps them too, and hdrestore asks the session,
# once back, to start them again (not a one-shot cron job whose time went by
# meanwhile); the session decides which are still needed. A turn cut halfway is
# not taken up again. What ran in the plain shells and Codex do not come back:
# hdsave lists them. A save can hold secrets (a command is kept whole), so only
# its owner can read it.

here=${0:A:h}
source "$here/../claude/ccupdate.sh"
zmodload zsh/datetime
umask 077

saves=${HDSESSIONS_DIR:-$HOME/.local/state/herdr-sessions}
boot=$(sysctl -n kern.bootsessionuuid)

usage() { echo "usage: hdsave [--auto] | hdrestore [-n] [file]" >&2; exit 2; }

mode=$1; shift 2>/dev/null
dry=0 file= auto=0
for arg; do
  case $arg in
    -n) [ "$mode" = restore ] || usage; dry=1 ;;
    --auto) auto=1 ;;
    -*) usage ;;
    *) [ "$mode" = restore ] && [ -z "$file" ] || usage; file=$arg ;;
  esac
done

mkdir -p "$saves"
# Other boots' markers, by their exact names: never a save.
for marker in "$saves"/*.claim(N/) "$saves"/*.restored(N.); do
  [[ ${marker:t:r} == "$boot" ]] || rm -r -- "$marker"
done
if (( auto )) && [ "$mode" = restore ]; then
  [ ! -e "$saves/$boot.restored" ] && mkdir "$saves/$boot.claim" 2>/dev/null || exit 0
  deadline=$(( EPOCHSECONDS + 420 ))
  until hc ls --json >/dev/null 2>&1 || (( EPOCHSECONDS > deadline )); do sleep 2; done
fi
hc ls --json >/dev/null 2>&1 || { echo "herdr-core is not running: open Herdr first" >&2; exit 1; }

# --- hdsave --------------------------------------------------------------------

# One session as a line of JSON.
save_claude() {
  local pane=$1 state=$2 pid reg id loop=0 cron=0 jobs=0 cc_status turn=false tasks
  local -a transcript
  pid=$(claude_pid "$pane")
  reg=~/.claude/sessions/$pid.json
  [ -n "$pid" ] && [ -f "$reg" ] ||
    { echo "$pane: NOT saved, no Claude Code session found" >&2; : >"$tmp/.missed"; return; }
  id=$(jq -r .sessionId "$reg")
  transcript=(~/.claude/projects/*/$id.jsonl(N[1]))
  (( ${#transcript} )) ||
    { echo "$pane: not saved, nothing was sent in it yet" >&2; return; }
  read -r loop cron jobs < <(claude_scheduled "$transcript" "$reg")
  cc_status=$(jq -r .status "$reg")
  [[ $cc_status == (idle|shell) && $state == (idle|done|working) ]] || turn=true
  tasks=$(python3 -I "$here/claude-tasks.py" "$transcript" "$pid" "$cc_status" "${loop:-0}") ||
    { echo "$pane: its background commands could NOT be read" >&2; tasks='{"background":[],"loop":null}'; }
  jq -c --arg pane "$pane" --arg cwd "$(claude_cwd "$pid" "$reg" "$id")" \
    --arg args "$(claude_args "$pane")" --argjson turn "$turn" \
    --argjson tasks "$tasks" --argjson jobs "${jobs:-0}" '{
      pane: $pane, pid: .pid, id: .sessionId, name: (.name // .sessionId), cwd: $cwd,
      args: ($args | split("\n") | map(select(. != ""))),
      started: .startedAt, jobs: $jobs, turn: $turn } + $tasks' "$reg"
}

save() {
  local tmp line pane agent state info lost
  local -a others before
  before=("$saves"/*.json(N))
  before=(${before:#*/$boot.json})
  (( auto && ${#before} )) && [ ! -e "$saves/$boot.restored" ] && exit 1
  tmp=$(mktemp -d) || exit 1
  trap 'rm -rf "$tmp"' EXIT
  for line in "${(@f)$(hc_terminals)}"; do
    [ -n "$line" ] || continue
    pane=${line%% *} agent=${${line#* }%% *} state=${line##* }
    if [ "$agent" = claude-code ]; then
      save_claude "$pane" "$state" >"$tmp/$pane" &
    elif [ "$pane" != "$HC_TERMINAL_ID" ]; then
      info=$(hc get "$pane" --json 2>/dev/null)
      [ "$(jq '.foreground.pid == .pid' <<<"$info")" = true ] ||
        others+=("$pane: $(jq -r '(.foreground.argv // ["?"]) | join(" ") | .[0:100]' <<<"$info")")
    fi
  done
  wait

  # Never an empty save over a good one.
  command cat "$tmp"/*(N) | jq -s --argjson at "$EPOCHSECONDS" '{ at: $at, sessions: . }' >"$saves/.new" &&
    [ "$(jq '.sessions | length' "$saves/.new")" -gt 0 ] ||
    { rm -f "$saves/.new"; echo "hdsave: no Claude Code session to save" >&2; exit 1; }
  if (( auto )); then
    # No session was gone by the time it was read, and each still runs.
    [ ! -e "$tmp/.missed" ] &&
      kill -0 $(jq '.sessions[].pid' "$saves/.new") 2>/dev/null ||
      { rm -f "$saves/.new"; exit 1; }
  fi
  mv "$saves/.new" "$saves/$boot.json"
  : >"$saves/$boot.restored"
  # The last ten boots are plenty.
  rm -f "$saves"/*.json(N.om[11,-1])

  file=$saves/$boot.json
  jq -r '.sessions[] | "\(.pane) (\(.name))" + ([
      (select(.jobs > 0) | "\(.jobs) cron job(s)"),
      (select(.background != []) | "\(.background | length) background command(s)"),
      (select(.loop) | "a /loop")
    ] | if . == [] then "" else ": " + join(", ") end)' "$file"
  print
  print -P "%B── saved: $(jq '.sessions | length' "$file") sessions ──%b"
  lost=$(jq -r '.sessions[] | select(.turn) | "  ⚠ \(.pane) (\(.name))"' "$file")
  [ -n "$lost" ] && print -P "%F{yellow}%Bin the middle of a turn, a reboot now would cut it:%b%f" && print -r -- "$lost"
  lost=$(jq -r '.sessions | group_by(.id)[] | select(length > 1) | "  ⚠ \(map(.pane) | join(", ")) (\(.[0].name))"' "$file")
  [ -n "$lost" ] && print -P "%F{yellow}%Bone session open in several terminals, only the first gets it back:%b%f" && print -r -- "$lost"
  (( ${#others} )) && print -P "%F{yellow}%Bnot saved, start by hand:%b%f" && printf '  ⚠ %s\n' "${others[@]}"
  print "after the reboot: open Herdr, it resumes them (by hand: hdrestore)"
}

# --- hdrestore -----------------------------------------------------------------

session_running() {
  local reg
  for reg in ~/.claude/sessions/*.json(N); do
    # A registry file can outlive its process, and after a reboot another
    # program may have its pid.
    [ "$(jq -r .sessionId "$reg" 2>/dev/null)" = "$1" ] &&
      [[ "$(ps -o command= -p "${reg:t:r}" 2>/dev/null)" == *claude* ]] && return 0
  done
  return 1
}

# A live terminal with its shell alone at an empty prompt.
shell_ready() {
  [ "$(hc get "$1" --json 2>/dev/null | jq '.state == "live" and .foreground.pid == .pid')" = true ] &&
    shell_prompt_is_empty "$1"
}

restore_claude() {
  local s=$1 pane id cwd label info crons='[]' ask= what i again
  local -a args transcript
  pane=$(jq -r .pane <<<"$s") id=$(jq -r .id <<<"$s") cwd=$(jq -r .cwd <<<"$s")
  label="$pane ($(jq -r .name <<<"$s"))"
  args=(${(f)"$(jq -r '.args[]' <<<"$s")"})
  again="(cd ${(q)cwd} && claude ${(j: :)${(@q)args}} --resume $id)"

  session_running "$id" && { echo "$label: already running"; return; }
  transcript=(~/.claude/projects/*/$id.jsonl(N[1]))
  (( ${#transcript} )) || { echo "$label: FAILED, its transcript is gone"; return; }
  [ -d "$cwd" ] || { echo "$label: FAILED, its folder is gone: $cwd"; return; }
  [ "$pane" = "$HC_TERMINAL_ID" ] && { echo "$label: SKIPPED, this terminal: $again"; return; }
  if (( auto )); then
    until shell_ready "$pane" || (( EPOCHSECONDS > deadline )); do sleep 2; done
  fi
  info=$(hc get "$pane" --json 2>/dev/null)
  [ -n "$info" ] || { echo "$label: SKIPPED, no such terminal any more: $again"; return; }
  [ "$(jq '.state == "live" and .foreground.pid == .pid' <<<"$info")" = true ] ||
    { echo "$label: SKIPPED, something else runs there: $again"; return; }
  shell_prompt_is_empty "$pane" ||
    { echo "$label: SKIPPED, its shell is not at an empty prompt: $again"; return; }

  # Read again now, so a one-shot job whose time went by is not made again.
  if (( $(jq .jobs <<<"$s") )); then
    crons=$(python3 -I "$ccupdate_dir/statusline-jobs.py" "$transcript" "$(jq -r .started <<<"$s")" --jobs 2>/dev/null)
    [[ $crons == '['*']' ]] || { crons='[]'; echo "$label: FAILED to read its cron jobs, they are not made again"; }
  fi
  ask=$(jq -r --argjson crons "$crons" '[
      (select($crons != []) | "Cron jobs: run CronList; then, with CronCreate, make again each of these that it does not list, with the same cron, prompt and recurring: \($crons | tojson)"),
      (select(.background != []) | "Background commands: start again each of these that is still needed, with the same tool and input, in its folder. Check first that it is not running already, and leave out one that had done its work or is not safe to run twice: \(.background | tojson)"),
      (select(.loop) | "A /loop was waiting: schedule it again with ScheduleWakeup and this input: \(.loop | tojson)")
    ] | join("\n\n")' <<<"$s")
  what=$(jq -r --argjson crons "$crons" '[
      (select($crons != []) | "\($crons | length) cron job(s)"),
      (select(.background != []) | "\(.background | length) background command(s)"),
      (select(.loop) | "its /loop")
    ] | join(", ")' <<<"$s")

  (( dry )) && { echo "$label: would resume in ${cwd/#$HOME/~}${what:+, then ask it to start again: $what}"; return; }

  hc_send "$pane" "$again" >/dev/null
  # Up to a minute: after a boot they all start at once, from a cold disk.
  for i in 1 2 3 4; do
    wait_until '[ "$(jq -r .sessionId ~/.claude/sessions/$(claude_pid $pane).json 2>/dev/null)" = "$id" ]' && break
    (( i < 4 )) || { echo "$label: FAILED, did not come back; by hand: $again"; return; }
  done
  if [ -n "$ask" ]; then
    { wait_until "prompt_is_empty $pane" || wait_until "prompt_is_empty $pane"; } &&
      hc_send "$pane" "hdrestore resumed this session after this machine rebooted, which ended what it had running. Start it again as below, and nothing else; then say in a few lines what is running again and what you left out.

$ask" >/dev/null ||
      { echo "$label: resumed, but FAILED to ask it to start again: $what"; return; }
  fi
  echo "$label: resumed${what:+, asked to start again: $what}"
}

restore() {
  local s out line
  local -a files
  if [ -z "$file" ]; then
    files=("$saves"/*.json(N.om))
    files=(${files:#*/$boot.json})
    file=${files[1]}
    [ -n "$file" ] || (( ! auto )) || { : >"$saves/$boot.restored"; exit 0; }
    [ -n "$file" ] || { echo "hdrestore: no save from before this boot in $saves" >&2; exit 1; }
  fi
  jq -e .sessions "$file" >/dev/null 2>&1 || { echo "hdrestore: not a save: $file" >&2; exit 1; }
  echo "saved $(strftime '%d/%m %H:%M' "$(jq .at "$file")"): $(jq '.sessions | length' "$file") sessions"
  out=$(mktemp) || exit 1
  trap 'rm -f "$out"' EXIT
  {
    # Two terminals on one session: the first gets it.
    while IFS= read -r s; do restore_claude "$s" & done < <(jq -c '.sessions | group_by(.id)[][0]' "$file")
    jq -r '.sessions | group_by(.id)[] | .[0] as $a | .[1:][]
      | "\(.pane) (\(.name)): SKIPPED, the same session as \($a.pane)"' "$file"
    wait
  } 2>&1 | tee "$out"
  (( dry )) || : >"$saves/$boot.restored"
  print
  print -P "%B── summary ──%b"
  print "resumed: $(command grep -c ': resumed' "$out")   would resume: $(command grep -c ': would resume' "$out")   already running: $(command grep -c ': already running' "$out")"
  if command grep -qE 'SKIPPED|FAILED' "$out"; then
    print -P "%F{red}%Bleft for you:%b%f"
    command grep -E 'SKIPPED|FAILED' "$out" | sed 's/^/  ✗ /'
  fi
}

case $mode in
  save) if (( auto )); then save >/dev/null 2>&1; else save; fi ;;
  restore)
    if (( auto )); then
      restore >"$saves/restore.log" 2>&1
      n=$(command grep -c ': resumed' "$saves/restore.log")
      left=$(sed -nE 's/^  ✗ (.*)\): (SKIPPED|FAILED|resumed).*/\1)/p' "$saves/restore.log" | paste -sd, - | sed 's/,/, /g')
      (( n )) || [ -n "$left" ] && print -r -- "$n resumed${left:+; left for you: $left (see restore.log in ~/.local/state/herdr-sessions)}"
    else
      restore
    fi ;;
  *) usage ;;
esac

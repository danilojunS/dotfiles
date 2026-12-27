#!/usr/bin/env python3
# What a running Claude Code session would lose with its process, besides its
# cron jobs (statusline-jobs.py has those), for hdsave:
#
#   claude-tasks.py <transcript> <pid> <status> <loop>
#
# Prints JSON: "background", the commands it has running in the background, each
# as it was asked for (Bash or Monitor, with its input) plus the folder it runs
# in; and "loop", the input of the pending /loop wakeup when <loop> is not 0.
#
# The running commands are Claude Code's children that source its shell
# snapshot, with the command itself in `eval '...'`; the transcript says which
# call each came from. While a turn runs (<status> is neither idle nor shell),
# one with no background call to its name is that turn's own, and left out.

import json
import re
import subprocess
import sys


def out(*cmd):
    return subprocess.run(cmd, capture_output=True, text=True, errors="replace").stdout


def key(command):
    # ps writes a newline as \012, and the shell quoting differs: compare what is
    # left without either.
    return re.sub(r"[\s'\"\\]", "", re.sub(r"\\0?1[12]", " ", command))


def main(path, pid, status, loop):
    calls, wake = {}, None
    with open(path, encoding="utf-8") as f:
        for line in f:
            if '"tool_use"' not in line:
                continue
            try:
                content = (json.loads(line).get("message") or {}).get("content")
            except ValueError:
                continue
            for c in content if isinstance(content, list) else []:
                if not isinstance(c, dict) or c.get("type") != "tool_use":
                    continue
                name, args = c.get("name"), c.get("input") or {}
                if name == "ScheduleWakeup" and not args.get("stop"):
                    wake = args
                elif name in ("Bash", "Monitor") and args.get("command"):
                    calls[key(args["command"])] = (name, args)

    tasks = []
    for child in out("pgrep", "-P", pid, "-f", "shell-snapshots").split():
        m = re.search(r"&& eval '(.*)' (?:< /dev/null )?&& pwd -P", out("ps", "-ww", "-o", "command=", "-p", child), re.S)
        if not m:
            continue
        raw = m.group(1).replace("'\"'\"'", "'")
        name, args = calls.get(key(raw), (None, {"command": raw}))
        if status not in ("idle", "shell") and name != "Monitor" and not args.get("run_in_background"):
            continue
        cwd = [l[1:] for l in out("lsof", "-a", "-p", child, "-d", "cwd", "-Fn").splitlines() if l.startswith("n")]
        tasks.append({"tool": name or "Bash", "input": args, "folder": cwd[0] if cwd else None})
    print(json.dumps({"background": tasks, "loop": wake if loop != "0" else None}, ensure_ascii=False))


if __name__ == "__main__":
    main(*sys.argv[1:5])

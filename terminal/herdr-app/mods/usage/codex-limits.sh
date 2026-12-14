#!/bin/zsh
# codex-limits: the Codex plan's limits, for the usage mod. Asks Codex's own
# app-server (account/rateLimits/read): it signs in as the codex CLI does,
# sends no prompt and spends nothing. Prints the answer's result as one line of
# JSON; nothing, exit 2, when there is no Codex here (the mod then leaves its
# section out); nothing, exit 1, when Codex does not answer in time.
codex=$(whence -p codex) || exit 2
out=$(mktemp -t codex-limits) || exit 1
trap 'rm -f "$out"' EXIT
zmodload zsh/datetime
end=$(( EPOCHSECONDS + 15 ))

# The requests, then stdin held open until the answer is in (the app-server
# quits at end of input).
{
  print -r -- '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"dotfiles-usage","version":"1"}}}'
  print -r -- '{"jsonrpc":"2.0","method":"initialized"}'
  print -r -- '{"jsonrpc":"2.0","id":2,"method":"account/rateLimits/read","params":{}}'
  while (( EPOCHSECONDS < end )) && ! grep -q '"id":2' "$out"; do sleep 0.2; done
} | "$codex" app-server >"$out" 2>/dev/null

grep -m1 '"id":2' "$out" | jq -ce '.result // empty' 2>/dev/null

# Local setup notes

These files come from ~/.dotfiles/terminal/herdr-app, linked in by its
install.sh: change them there, then commit. The layout and settings.json are
the app's own (copied once, or a single key set), so changes to them stay on
this machine.

- Keys migrated from the herdr TUI. `ctrl-a` opens `mods/prefix`, a tmux-style
  prefix popup: the next key runs the action (its help lists them); `ctrl-a`
  again sends a literal ctrl-a. Copy mode is `[`, resize mode `r`.
- `ctrl-h/j/k/l` move between panes directly (taken from programs on purpose,
  as in the TUI).
- Ctrl+Tab shows or hides the app from anywhere: `herdr-toggle`, a small helper
  started at login (herdr-toggle.swift in the same folder).
- `layouts/personal.json` uses `mods/machine-pane` as the pane header: a pane on
  another machine (an `ssh` session, or a space on a remote machine) gets a
  header in a dark shade of that machine's theme, from ~/.ssh/themes, with a
  badge naming it, and the focused pane's frame in the machine's bright colour.
  That mod rewrites the layout's `pane.focus.color` as focus moves.
- Themes: `themes/manjuu.json`, the Ghostty and iTerm colours, and
  `themes/shiba.json`, the shiba flavour (black and tan, dark yellow accent),
  and `themes/matcha.json`, the matcha flavour (green-black, matcha green
  accent).
  A shell sets its machine's colours from ~/.ssh/host-theme
  (~/.dotfiles/shell/ssh-theme.sh).

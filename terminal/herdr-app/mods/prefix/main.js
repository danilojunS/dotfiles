// A tmux-style prefix, carried over from the herdr TUI's config.toml
// (prefix = ctrl+a). keys.json opens this popup on ctrl-a; the next key runs
// the action and closes it. Esc (or any unbound key) cancels.
//
//   | v     split right          -       split down
//   h j k l focus pane           H J K L move (swap) the pane
//   tab     next pane            S-tab   previous pane
//   z       zoom pane            r       resize mode (hjkl/arrows, Esc ends)
//   x       close pane (confirm) P       rename pane
//   c       new tab              X       close tab
//   n p     next/previous tab    1..9    go to tab
//   T       rename tab
//   ( )     previous/next space  N W D   new/rename/close space
//   < >     previous/next agent  w g     picker
//   b \     toggle sidebar       a       send a line to every pane in the tab
//   s       settings             ?       keys help
//   [       copy mode (hjkl/arrows, 0 $, ctrl-u/d, g G, v line, y copy, / search)
//   G       new git worktree     o       jump to the agent that needs you
//   e       open the scrollback in nvim, in a split below
//   ctrl-a  send a literal ctrl-a to the program

import { View, div } from "gpui-kit";
import { v_flex, h_flex, InputState, Input } from "gpui-base";
import { run, props, closeOverlay, openOverlay, theme, focused, panes, agents, hc, exec, home, window as hostWindow } from "herdr";
// On Windows there is no /bin/sh: Git's bash runs the helper commands, and the
// app lives under AppData rather than ~/.local/bin.
const WIN = hostWindow()?.platform === "windows";
const SH = WIN ? "C:/Program Files/Git/bin/bash.exe" : "/bin/sh";
const HERDR_APP = () => WIN
  ? home().split(String.fromCharCode(92)).join("/") + "/AppData/Local/Programs/herdr-app/herdr-app.exe"
  : `${home()}/.local/bin/herdr-app`;


const ACTIONS = {
  "|": ["pane.split", { direction: "right" }],
  v: ["pane.split", { direction: "right" }],
  "-": ["pane.split", { direction: "down" }],
  "(": ["space.prev", {}],
  ")": ["space.next", {}],
  "<": ["agent.prev", {}],
  ">": ["agent.next", {}],
  h: ["pane.go", { direction: "left" }],
  j: ["pane.go", { direction: "down" }],
  k: ["pane.go", { direction: "up" }],
  l: ["pane.go", { direction: "right" }],
  b: ["layout.toggle", { id: "sidebar" }],
  "\\": ["layout.toggle", { id: "sidebar" }],
  c: ["tab.new", {}],
  n: ["tab.next", {}],
  p: ["tab.prev", {}],
  X: ["tab.close", {}],
  T: ["tab.rename", {}],
  P: ["pane.rename", {}],
  N: ["space.new", {}],
  W: ["space.rename", {}],
  D: ["space.close", {}],
  w: ["mod.open", { name: "picker" }],
  g: ["mod.open", { name: "picker" }],
  s: ["app.settings", {}],
  "?": ["app.help", {}],
};
for (let i = 1; i <= 9; i++) ACTIONS[String(i)] = ["tab.select", { index: i }];

const SWAP = { H: "left", J: "down", K: "up", L: "right" };
const RESIZE = { h: "left", j: "down", k: "up", l: "right", left: "left", down: "down", up: "up", right: "right" };

// Copy mode: keys that move the selection's moving end.
const COPY_MOVE = {
  h: "left", j: "down", k: "up", l: "right", left: "left", down: "down", up: "up", right: "right",
  "0": "line_start", "$": "line_end", g: "home", G: "end",
};

const HELP = [
  ["| v", "split right"], ["-", "split down"],
  ["hjkl", "focus pane"], ["HJKL", "move pane"],
  ["tab", "next pane"], ["z", "zoom"],
  ["r", "resize mode"], ["x", "close pane"],
  ["c", "new tab"], ["X", "close tab"],
  ["n p", "next/prev tab"], ["1-9", "go to tab"],
  ["( )", "prev/next space"], ["< >", "prev/next agent"],
  ["T P W", "rename tab/pane/space"], ["N D", "new/close space"],
  ["b \\", "sidebar"], ["a", "send to all panes"],
  ["w g", "picker"], ["s ?", "settings/help"],
  ["[", "copy mode"], ["e", "scrollback in nvim"],
  ["o", "agent needing you"], ["G", "new worktree"],
];

export default class Prefix extends View {
  init(_props, cx) {
    this.mode = "keys";
    this.handle = cx.focus_handle();
    this.handle.focus();
  }

  close() { closeOverlay(props()?.overlay); }

  key(e, cx) {
    cx.stop_propagation();
    if (this.mode === "resize") return this.resizeKey(e, cx);
    if (this.mode === "copy") return this.copyKey(e, cx);
    if (e.key === "escape") return this.close();
    let ch = e.key_char ?? e.key;
    // Some layouts report a shifted letter as the lower-case key plus shift.
    if (e.modifiers.shift && /^[a-z]$/.test(e.key)) ch = e.key.toUpperCase();
    if (e.modifiers.control && e.key === "a") {
      this.close();
      return run("terminal.send_key", { keys: "ctrl-a" });
    }
    const pane = focused()?.pane;
    if (e.key === "tab") {
      this.close();
      return this.cycle(e.modifiers.shift ? -1 : 1);
    }
    if (ch === "x") {
      this.close();
      if (!pane) return;
      return openOverlay({
        mod: "confirm", kind: "dialog", width: 320, height: 150,
        props: { title: "Close pane?", detail: "", command: { name: "pane.close", args: { pane } } },
      });
    }
    if (ch === "z") {
      this.close();
      if (pane) run("pane.zoom", { pane });
      return;
    }
    if (ch === "r") {
      this.mode = "resize";
      this.pane = pane;
      return cx.notify();
    }
    if (ch === "a") return this.startSend(cx);
    if (ch === "[") {
      this.term = focused()?.terminal;
      if (!this.term) return this.close();
      this.mode = "copy";
      this.selecting = false;
      return cx.notify();
    }
    if (ch === "G") {
      const f = focused();
      this.close();
      if (!f) return;
      return openOverlay({ mod: "worktree", kind: "dialog", width: 460, height: 280,
        props: { space: f.space, folder: f.cwd, action: "new" } });
    }
    if (ch === "o") { this.close(); return this.jumpToAgent(); }
    if (ch === "e") { this.close(); return this.scrollback(pane); }
    if (SWAP[ch]) {
      // Shift+H/J/K/L moves the focused pane itself, as in the TUI.
      this.close();
      if (pane) run("pane.swap", { pane, direction: SWAP[ch] });
      return;
    }
    const action = ACTIONS[ch];
    if (action && action[0] === "pane.go") {
      // pane.go starts from whatever holds the keyboard, which is this popup
      // until it closes. Start the move first (closing cancels calls not yet
      // started) and let it wait a moment for the popup to be gone.
      const bin = HERDR_APP();
      exec(SH, ["-c", `sleep 0.08; exec "${bin}" do pane.go --direction ${action[1].direction}`])
        .catch((err) => console.log("prefix: pane.go failed", String(err)));
      return this.close();
    }
    this.close();
    if (action) run(action[0], action[1]);
  }

  // Resize mode, like the TUI's prefix+r: h/j/k/l or the arrows move the
  // focused pane's border (shift for bigger steps) until Esc or Enter.
  resizeKey(e, cx) {
    if (e.key === "escape" || e.key === "enter" || e.key === "q") return this.close();
    const direction = RESIZE[e.key.toLowerCase()];
    if (!direction || !this.pane) return;
    run("pane.resize", { pane: this.pane, direction, px: e.modifiers.shift ? 120 : 40 });
  }

  // Copy mode, like the TUI's prefix+[: the selection starts at the program's
  // cursor on the first move; y or Enter copies, / searches, Esc leaves.
  copyKey(e, cx) {
    const t = this.term;
    const k = e.key === "escape" || e.key === "enter" ? e.key : (e.key_char ?? e.key);
    if (k === "escape" || k === "q") {
      run("terminal.clear_selection", { terminal: t });
      return this.close();
    }
    if (k === "y" || k === "enter") return this.afterClose("terminal.copy", `terminal.clear_selection --terminal ${t}`);
    if (k === "/") return this.afterClose("terminal.search");
    if (k === "v") {
      run("terminal.select", { terminal: t, at: "cursor", mode: "line" });
      this.selecting = true;
      return;
    }
    let direction = COPY_MOVE[k] ?? COPY_MOVE[e.key];
    if (e.modifiers.control && e.key === "u") direction = "page_up";
    if (e.modifiers.control && e.key === "d") direction = "page_down";
    if (!direction) return;
    if (!this.selecting) {
      run("terminal.select", { terminal: t, at: "cursor" });
      this.selecting = true;
    }
    run("terminal.adjust_selection", { terminal: t, direction });
  }

  // Commands that act on the terminal holding the keyboard (copy, search) wait
  // for this popup to close first, as pane.go does.
  afterClose(...commands) {
    const bin = HERDR_APP();
    const line = commands.map((c) => `"${bin}" do ${c}`).join("; ");
    exec(SH, ["-c", `sleep 0.08; ${line}`]).catch((err) => console.log("prefix:", String(err)));
    this.close();
  }

  // prefix+o: the agent waiting on you, else the one that finished last.
  jumpToAgent() {
    const all = agents();
    const pick = (status) => all.filter((a) => a.status === status).sort((a, b) => (b.since ?? 0) - (a.since ?? 0))[0];
    const a = pick("blocked") ?? pick("done");
    if (a) run("agent.focus", { terminal: a.address });
  }

  // prefix+e: the pane's screen and history, read-only in nvim, in a split
  // below, at the end. It runs on the pane's own machine, so the address is
  // that machine's (host/t3 there is t3).
  scrollback(pane) {
    const t = focused()?.terminal;
    if (!pane || !t) return;
    const local = t.split("/").pop();
    run("pane.split", { pane, direction: "down",
      argv: ["/bin/zsh", "-lc", `hc read ${local} | nvim -R -c 'normal G' -`] });
  }

  // prefix+tab / shift-tab: the next or previous pane of the tab, wrapping.
  cycle(step) {
    const here = focused();
    if (!here?.pane) return;
    const list = panes().filter((p) => p.tab === here.tab).map((p) => p.pane ?? p.id).filter(Boolean);
    const at = list.indexOf(here.pane);
    if (list.length < 2 || at < 0) return;
    run("pane.focus", { pane: list[(at + step + list.length) % list.length] });
  }

  startSend(cx) {
    this.tab = focused()?.tab;
    this.mode = "send";
    this.input = InputState.new({ value: "" });
    this.input.on("submit", () => this.sendAll());
    this.input.focus();
    cx.notify();
  }

  sendAll() {
    const text = this.input.value();
    const terminals = panes().filter((p) => p.tab === this.tab && p.terminal).map((p) => p.terminal);
    this.close();
    if (!text) return;
    // hc send pastes and presses Enter; agent panes get it as a prompt.
    for (const t of terminals) hc(["send", t, text]).catch(() => {});
  }

  render() {
    const t = theme();
    const box = v_flex().id("prefix").w_full().p(14).gap(8).bg(t.popover).text_color(t.foreground).text_size(12.5);
    if (this.mode === "send") {
      return box
        .on_key_down((e, cx) => { if (e.key === "escape") { cx.stop_propagation(); this.close(); } })
        .child(div().text_color(t.dim).child("Send to all panes in this tab (Enter)"))
        .child(Input.new(this.input).h(34).px(10).rounded(8).border_1().border_color(t.accent).bg(t.background));
    }
    if (this.mode === "copy") {
      return box
        .track_focus(this.handle)
        .on_key_down((e, cx) => this.key(e, cx))
        .child(div().text_color(t.accent).child("Copy"))
        .child(div().text_color(t.muted).child("hjkl / arrows, 0 $, ctrl-u/d, g G move · v line · y or Enter copy · / search · Esc leaves"));
    }
    if (this.mode === "resize") {
      return box
        .track_focus(this.handle)
        .on_key_down((e, cx) => this.key(e, cx))
        .child(div().text_color(t.accent).child("Resize"))
        .child(div().text_color(t.muted).child("h j k l / arrows move the border (shift: bigger). Esc or Enter ends."));
    }
    return box
      .track_focus(this.handle)
      .on_key_down((e, cx) => this.key(e, cx))
      .child(div().text_color(t.dim).child("ctrl-a …"))
      .child(
        div().flex().flex_wrap().gap_y(4).children(HELP.map(([k, label]) =>
          h_flex().w(212).gap(8)
            .child(div().w(46).text_color(t.accent).child(k))
            .child(div().text_color(t.muted).child(label)))),
      );
  }
}

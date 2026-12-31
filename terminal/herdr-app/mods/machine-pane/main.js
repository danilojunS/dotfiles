import { View, div, svg, image } from "gpui-kit";
import { h_flex } from "gpui-base";
import { panes, props, run, theme, home, terminals, spaces, exec, hc, layout } from "herdr";

// A copy of the shipped sheet-pane header that makes another machine obvious:
// a pane on another machine gets a header in that host's colours and a badge
// with its name. Two ways a pane counts as remote:
//   - its terminal carries `remote.host` (and `remote.bg`/`remote.fg`), set by
//     the ssh wrapper in ~/.dotfiles/shell/ssh-theme.sh for the length of an
//     interactive `ssh`;
//   - its space lives on another machine (herdr-core there).
// Colours come from ~/.ssh/themes through the same wrapper's lookup, so one
// map drives Ghostty, the TUI and this.

// Each remote pane gets two colours from its host's theme background (as in
// ~/.ssh/themes): `accent`, bright, for the focused pane's frame; and `bg`,
// a darker shade of the theme background for the header, so the header says
// "another machine" without pulling the eye.

// Bright colours picked by hand, by theme background; others are made vivid.
const ACCENT = {
  "1e1e2e": "#f5c2e7", // mocha: Catppuccin pink
  "151210": "#b8961c", // shiba: dark yellow
  "121a14": "#9ccc65", // matcha: matcha green
};
// How dark the header is: the theme background with this much black mixed in.
const HEADER_SHADE = 0.3;

// Fallback for a remote host with no line in ~/.ssh/themes: red on purpose.
const UNTHEMED = { accent: "#b4261a", bg: "#5a1a14" };

function mix(a, b, weight) {
  const ch = (hex, i) => parseInt(hex.slice(i, i + 2), 16);
  return "#" + [1, 3, 5].map(i => Math.round(ch(b, i) + (ch(a, i) - ch(b, i)) * weight)
    .toString(16).padStart(2, "0")).join("");
}

// The colours for a theme background given as six hex digits.
function colours(bg) {
  const accent = ACCENT[bg.toLowerCase()] ?? vivid("#" + bg);
  return { accent, bg: mix("#000000", "#" + bg, HEADER_SHADE) };
}

// Machine name -> { accent, bg } (or null while resolving / unthemed), per process.
const machineColours = new Map();

function resolveMachine(machine, cx) {
  if (machineColours.has(machine)) return;
  machineColours.set(machine, null);
  // This computer's ~/.ssh/themes first; where that can't be asked (Windows has
  // no zsh), the machine's own theme, the one its shells paint themselves:
  // through zsh on a Mac, through PowerShell on a Windows machine.
  const ask = async (on, fn, ...args) => {
    try {
      const r = await exec("/bin/zsh", ["-c",
        `source "$HOME/.dotfiles/shell/ssh-theme.sh" && ${fn} "$@"`, "_", ...args], on ? { on } : undefined);
      const bg = r.stdout.trim().split(":")[0];
      return /^[0-9a-fA-F]{6}$/.test(bg) ? bg : null;
    } catch (_) { return null; }
  };
  // A Windows machine has no zsh either: its theme is the first word of its
  // ~/.ssh/host-theme, and its background that theme's file in the dotfiles.
  const askWindows = async (on) => {
    try {
      const r = await exec("powershell", ["-NoProfile", "-Command",
        '$n = (Get-Content "$HOME/.ssh/host-theme" -ErrorAction Stop | Where-Object { $_ -notmatch "^\\s*(#|$)" } | Select-Object -First 1) -split "\\s+" | Where-Object { $_ } | Select-Object -First 1; ' +
        '(Get-Content -Raw "$HOME/.dotfiles/terminal/herdr-app/themes/$n.json" | ConvertFrom-Json).background'], { on });
      const bg = r.stdout.trim().replace(/^#/, "");
      return /^[0-9a-fA-F]{6}$/.test(bg) ? bg : null;
    } catch (_) { return null; }
  };
  cx.spawn(async (cx) => {
    const bg = await ask(null, "_ssh_theme_target", machine) ?? await ask(machine, "_ssh_theme_host_spec") ??
      await askWindows(machine);
    if (bg) machineColours.set(machine, colours(bg));
    cx.notify();
  });
}

// A remote pane's background, text and cursor colours are the ones its shell
// sent when it started (~/.dotfiles/shell/ssh-theme.sh). The app forgets them
// when it restarts, and a pane at its prompt or running an agent sends none
// again, so it shows the local theme's until a new prompt. The first time this
// run of the app shows a remote pane, paint them again from its machine,
// straight into the tty of the pane's shell; twice, as the shell does itself.
// The app drops colours sent while a pane is not on screen, and this header
// renders for panes in tabs that are not shown too (every remote tab, when the
// mod reloads), so only a pane in the shown tab is painted, and one whose tab
// went away before both were sent is tried again the next time it is shown.
// A pane can lose them later too (a program in it resets them, the app drops
// them), so every time another tab is shown its remote panes are painted again.
const repainted = new Set();
let shownTab;

function noteShownTab() {
  const tab = spaces().find(s => s.active)?.tabs.find(t => t.active)?.id;
  if (tab !== shownTab) { shownTab = tab; repainted.clear(); }
}

function tabShown(tab) {
  const space = spaces().find(s => s.tabs.some(t => t.id === tab));
  return !!space?.active && !!space.tabs.find(t => t.id === tab)?.active;
}

// Paint the machine's colours into the terminal of its process `pid`: through
// zsh on a Mac (it writes to the pane's tty), else through PowerShell on a
// Windows machine (terminal/powershell/paint-pid.ps1 attaches to the pane's
// console and writes there). A machine found to have no zsh is not asked again.
const noZsh = new Set();

async function paintPid(machine, pid) {
  if (!noZsh.has(machine)) {
    try {
      await exec("/bin/zsh", ["-c",
        'source "$HOME/.dotfiles/shell/ssh-theme.sh" && _ssh_theme_paint_pid "$1"', "_", String(pid)],
        { on: machine });
      return;
    } catch (e) {
      // Only a zsh that is not there; an unreachable machine is tried again.
      if (!/cannot start|no such file|cannot find/i.test(String(e?.message ?? e))) throw e;
      noZsh.add(machine);
    }
  }
  await exec("powershell", ["-NoProfile", "-ExecutionPolicy", "Bypass", "-Command",
    `& "$HOME\\.dotfiles\\terminal\\powershell\\paint-pid.ps1" ${Number(pid)}`], { on: machine });
}

function repaint(address, tab, machine, cx) {
  if (!address || repainted.has(address) || !tabShown(tab)) return;
  repainted.add(address);
  cx.spawn(async (cx) => {
    try {
      const pid = JSON.parse((await hc(["get", address, "--json"])).stdout).pid;
      if (!pid) return;
      for (const wait of [300, 1500]) {
        await cx.sleep(wait);
        if (!tabShown(tab)) { repainted.delete(address); return; }
        await paintPid(machine, pid);
      }
    } catch (_) {}
  });
}

// Theme backgrounds are dark by design, close to a local terminal's, so they
// don't stand out as a header. Keep the host's hue and make it vivid instead.
function vivid(hex) {
  const [r, g, b] = [1, 3, 5].map(i => parseInt(hex.slice(i, i + 2), 16) / 255);
  const max = Math.max(r, g, b), min = Math.min(r, g, b), d = max - min;
  let h = 0;
  if (d) h = max === r ? ((g - b) / d) % 6 : max === g ? (b - r) / d + 2 : (r - g) / d + 4;
  h = (h * 60 + 360) % 360;
  const sat = 0.62, light = 0.42;
  const c = (1 - Math.abs(2 * light - 1)) * sat, x = c * (1 - Math.abs((h / 60) % 2 - 1)), m = light - c / 2;
  const [r1, g1, b1] = h < 60 ? [c, x, 0] : h < 120 ? [x, c, 0] : h < 180 ? [0, c, x] : h < 240 ? [0, x, c] : h < 300 ? [x, 0, c] : [c, 0, x];
  return "#" + [r1, g1, b1].map(v => Math.round((v + m) * 255).toString(16).padStart(2, "0")).join("");
}

function remoteOf(p, cx) {
  const term = terminals().find(t => t.address === p.terminal);
  const labels = term?.labels ?? {};
  const host = labels["remote.host"];
  if (host) {
    const bg = labels["remote.bg"];
    return { host, ...(/^[0-9a-fA-F]{6}$/.test(bg ?? "") ? colours(bg) : UNTHEMED) };
  }
  const machine = spaces().find(s => s.tabs.some(t => t.id === p.tab))?.machine;
  if (machine) {
    noteShownTab();
    resolveMachine(machine, cx);
    repaint(p.terminal, p.tab, machine, cx);
    return { host: machine, ...(machineColours.get(machine) ?? UNTHEMED) };
  }
  return null;
}

// The focused pane's frame in its machine's header colour. Herdr has one focus
// colour for every pane, in the layout (pane.focus.color), so the focused
// pane's header sets it there whenever focus moves to another machine, and
// puts the layout's own colour back for this computer.
// Compared against the layout's own colour every time, never against one
// remembered here: the layout changes under a header (the app reloads it,
// another pane's header sets it), and a remembered colour then skipped the
// change, leaving a machine's frame on this computer's panes or the other
// way round.
const LOCAL_FOCUS = "accent";

function focusPath(node, path = []) {
  if (!node || typeof node !== "object") return null;
  if (node.pane && typeof node.pane === "object" && node.pane.focus) return [...path, "pane", "focus"];
  for (const [k, v] of Object.entries(node)) {
    const found = focusPath(v, [...path, k]);
    if (found) return found;
  }
  return null;
}

function followFocus(colour) {
  const tree = layout();
  const path = focusPath(tree);
  if (!path) return;
  const focus = path.reduce((n, k) => n[k], tree);
  if (focus.color === colour) return;
  const copy = JSON.parse(JSON.stringify(tree));
  path.reduce((n, k) => n[k], copy).color = colour;
  run("layout.set", { layout: copy });
}

function icon(p, size, color) {
  if (!p?.icon) return null;
  return p.tint ? svg(p.icon).size(size).flex_none().text_color(color) : image(p.icon).w(size).h(size).flex_none();
}

function folder(cwd) {
  if (!cwd) return "";
  const h = home();
  return cwd === h ? "~" : cwd.startsWith(h + "/") ? "~" + cwd.slice(h.length) : cwd;
}

function programInk(theme, background) {
  const rgb = [1, 3, 5].map(i => parseInt(background.slice(i, i + 2), 16));
  const linear = channel => {
    const srgb = channel / 255;
    return srgb <= 0.04045 ? srgb / 12.92 : ((srgb + 0.055) / 1.055) ** 2.4;
  };
  const light = 0.2126 * linear(rgb[0]) + 0.7152 * linear(rgb[1]) + 0.0722 * linear(rgb[2]);
  const black = (light + 0.05) / 0.05;
  const white = 1.05 / (light + 0.05);
  const ink = black >= white ? 0 : 255;
  const mix = weight => "#" + rgb.map(channel =>
    Math.round(channel + (ink - channel) * weight).toString(16).padStart(2, "0")
  ).join("");
  const foreground = mix(1);
  return {
    ...theme, foreground, muted: foreground, dim: mix(0.78), hover: mix(0.12),
    accent: foreground, working: foreground, blocked: foreground, done: foreground,
  };
}

export default class Pane extends View {
  init() { this.hovered = false; }

  button(t, id, icon, command, args) {
    return div()
      .id(id)
      .p(3)
      .rounded(4)
      .text_color(t.dim)
      .hover((s) => s.bg(t.hover).text_color(t.foreground))
      .on_click((_e, cx) => {
        cx.stop_propagation();
        run(command, args);
      })
      .child(svg(`mods/pane/${icon}.svg`).size(14));
  }

  render(cx) {
    const pane = props()?.pane;
    const all = panes();
    const p = all.find(p => p.pane === pane);
    if (!p) return div();
    const base = theme();
    const remote = remoteOf(p, cx);
    if (p.focused) followFocus(remote ? remote.accent : LOCAL_FOCUS);
    const background = remote ? remote.bg : p.program_background;
    const t = background ? programInk(base, background) : base;
    // A program that sets no title leaves the terminal's address ("t16"): that isn't a name.
    const title = p.title && p.title !== p.terminal && !/^t\d+$/.test(p.title) ? p.title : null;
    const name = p.name || ((p.program?.agent || p.program?.shell) && p.program.name) || title || p.program?.name || "terminal";
    const pic = icon(p.program, 14, p.focused ? t.foreground : t.dim);
    const st = p.status;
    return h_flex()
      .id(`pane-head-${pane}`)
      .size_full()
      .px(14)
      .gap(8)
      .items_center()
      .when(!background, el => el.bg(t.background))
      .text_size(12.5)
      .on_hover((hovered, cx) => { this.hovered = hovered; cx.notify(); })
      .on_click(() => run("pane.focus", { pane }))
      .when(Boolean(remote), el => el.bg(background).child(
        h_flex().flex_none().h(20).px(8).gap(5).items_center().rounded(6)
          .bg(t.foreground + "26").text_size(11.5).font_semibold().text_color(t.foreground)
          .child(svg("mods/machine-pane/remote.svg").size(12))
          .child(remote?.host ?? "")))
      .when(Boolean(pic), (el) => el.child(div().flex_none().opacity(p.focused || background ? 1 : 0.6).child(pic)))
      .child(div().flex_none().truncate().max_w(260).font_medium().text_color(p.focused ? t.foreground : t.muted).child(name))
      .when(p.zoomed, el => el.child(h_flex().id(`ph-zoomed-${pane}`).flex_none().h(20).px(7).gap(5).items_center().rounded(6)
        .bg(t.accent + "24").text_size(11).font_medium().text_color(t.accent).cursor_pointer()
        .hover(s => s.bg(t.accent + "38")).tooltip("Show all panes")
        .on_click((_e, cx) => { cx.stop_propagation(); run("pane.zoom", { pane }); })
        .child(svg("mods/pane/unzoom.svg").size(12))
        .child(`Zoomed · ${all.filter(o => o.tab === p.tab).length} panes`)))
      .child(div().flex_1().truncate().text_color(t.dim).child(p.branch ? `${folder(p.cwd)} · ${p.branch}` : folder(p.cwd)))
      .when(st === "working", el => el.child(svg("mods/workspace-chrome/spinner.svg").size(12).flex_none().text_color(t.working).spin(900)))
      .when(st === "blocked", el => el.child(div().flex_none().px(6).h(18).flex().items_center().rounded(5).bg(t.blocked + "26").text_size(10.5).font_semibold().text_color(t.blocked).child("Needs you")))
      .when(st === "done", el => el.child(div().size(7).flex_none().rounded(4).bg(t.done)))
      .when(this.hovered, el => el
        .child(this.button(t, `ph-r-${pane}`, "split-right", "pane.split", { direction: "right", pane }))
        .child(this.button(t, `ph-d-${pane}`, "split-down", "pane.split", { direction: "down", pane }))
        .child(this.button(t, `ph-z-${pane}`, p.zoomed ? "unzoom" : "zoom", "pane.zoom", { pane }))
        .child(this.button(t, `ph-x-${pane}`, "close", "pane.close", { pane })));
  }
}

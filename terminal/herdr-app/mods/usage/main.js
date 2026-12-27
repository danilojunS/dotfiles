// usage: how much of the Claude and Codex plans' limits is used, at the foot
// of the sidebar. One row per window (5h, 7d, and Claude's per model when
// Claude Code sends them): a bar, the percentage, and when it resets. A thin
// mark on the bar is how much of the window has gone by: a bar past its mark
// is ahead of pace. Narrower than 160px (the folded sidebar), only the
// percentages show. A client this machine does not have gets no section.
//
// Claude: ~/.cache/claude-usage.json, which Claude Code's status line
// (shell/_tools/claude/statusline.sh, statusline.ps1 on Windows) writes from
// the rate_limits it gets with every reply; its plan from ~/.claude.json (the
// account's tiers, no token).
// Codex: codex-limits.sh beside this file (codex-limits.ps1 on Windows), every
// 5 minutes, which asks Codex's own app-server, plan included. Nothing here
// reads a credential.
//
// One thing apart from usage, here because this mod is always on screen: the
// Claude Code sessions around a reboot (shell/_tools/herdr/hdsessions.sh). As
// the app quits it has hdsave write them down; the first time it opens after a
// boot it has hdrestore resume them.
import { View, div, image } from "gpui-kit";
import { h_flex, v_flex } from "gpui-base";
import { appHome, checking, exec, home, notify, readTextFile, theme, window } from "herdr";

const CLAUDE = {
  five_hour: { label: "5h", length: 5 * 3600 },
  seven_day: { label: "7d", length: 7 * 86400 },
  seven_day_opus: { label: "Opus", length: 7 * 86400 },
  seven_day_sonnet: { label: "Sonnet", length: 7 * 86400 },
};
const DAYS = ["dom", "seg", "ter", "qua", "qui", "sex", "sáb"];
const CLAUDE_STALE = 30 * 60;
const CODEX_EVERY = 5 * 60;
const CODEX_STALE = 15 * 60;

const pad = (n) => String(n).padStart(2, "0");
const clock = (d) => `${pad(d.getHours())}:${pad(d.getMinutes())}`;

function resetLabel(at, now) {
  const d = new Date(at * 1000), today = new Date(now * 1000);
  return d.toDateString() === today.toDateString() ? clock(d) : `${DAYS[d.getDay()]} ${clock(d)}`;
}

function span(seconds) {
  const m = Math.max(0, Math.round(seconds / 60));
  if (m < 60) return `${m}min`;
  const h = Math.floor(m / 60);
  if (h < 24) return `${h}h${pad(m % 60)}`;
  return `${Math.floor(h / 24)}d ${h % 24}h`;
}

// "team · max 5x" from Claude Code's account record: the organization's kind
// (only a team or enterprise one is worth saying) and the user's rate tier.
function claudePlan(account) {
  if (!account) return null;
  const org = { claude_team: "team", claude_enterprise: "enterprise" }[account.organizationType];
  const tier = String(account.userRateLimitTier ?? account.organizationRateLimitTier ?? "");
  const m = tier.match(/claude_(max|pro)(?:_(\d+x))?/);
  const level = m ? [m[1], m[2]].filter(Boolean).join(" ") : null;
  return [org, level].filter(Boolean).join(" · ") || null;
}

function windowLabel(mins) {
  if (mins % 1440 === 0) return `${mins / 1440}d`;
  if (mins % 60 === 0) return `${mins / 60}h`;
  return `${mins}m`;
}

// One row: a window past its reset is back at 0.
function row(key, label, length, used, resets, now) {
  const over = resets && resets <= now;
  const elapsed = resets && !over && length ? 1 - (resets - now) / length : null;
  return { key, label, used: over ? 0 : used, resets: over ? null : resets, elapsed };
}

export default class Usage extends View {
  init(_props, cx) {
    this.claude = null;
    this.codex = null;      // { at, result } of the last answer
    this.codexTried = 0;
    this.plan = null;
    // Which clients this machine has: only those get a section. null until
    // known. Looked for again with each reading, so one installed later shows.
    this.has = { claude: null, codex: null };
    this.width = 240;
    if (checking()) return;
    this.loadClaude(cx);
    this.loadPlan(cx);
    this.loadCodex(cx);
    this.restoreSessions(cx);
    cx.timer.every(10 * 60 * 1000, (cx) => this.loadPlan(cx));
    cx.timer.every(15000, (cx) => {
      this.loadClaude(cx);
      // Codex is asked over the network: only while the window can be seen.
      if (window()?.visible !== false && Date.now() / 1000 - this.codexTried >= CODEX_EVERY) this.loadCodex(cx);
    });
  }

  // Does nothing but the first time after a boot: the script keeps track.
  restoreSessions(cx) {
    if (window()?.platform === "windows") return;
    cx.spawn(async (_cx) => {
      try {
        const r = await exec("zsh", [`${home()}/.dotfiles/shell/_tools/herdr/hdsessions.sh`, "restore", "--auto"], { timeout: 600000 });
        const said = r.stdout.trim();
        if (said) notify({ title: "Claude sessions", body: said, timeout: 30000 });
      } catch (_) {
        // Still there by hand: hdrestore.
      }
    });
  }

  loadClaude(cx) {
    cx.spawn(async (cx) => {
      try {
        const text = await readTextFile(`${home()}/.cache/claude-usage.json`);
        this.claude = text ? JSON.parse(text) : null;
      } catch (_) {
        this.claude = null;
      }
      cx.notify();
    });
  }

  loadPlan(cx) {
    cx.spawn(async (cx) => {
      try {
        // Claude Code's own config: there once it has run on this machine.
        const text = await readTextFile(`${home()}/.claude.json`);
        this.has.claude = text != null;
        this.plan = claudePlan(text ? JSON.parse(text).oauthAccount : null);
      } catch (_) {
        this.plan = null;
      }
      cx.notify();
    });
  }

  loadCodex(cx) {
    this.codexTried = Date.now() / 1000;
    cx.spawn(async (cx) => {
      try {
        // Windows has no zsh: codex-limits.ps1 there does the same.
        const r = window()?.platform === "windows"
          ? await exec("pwsh", ["-NoProfile", "-File", `${appHome()}/mods/usage/codex-limits.ps1`], { timeout: 30000 })
          : await exec("zsh", [`${appHome()}/mods/usage/codex-limits.sh`], { timeout: 30000 });
        // 2: no codex on this machine. Any other failure keeps the section.
        this.has.codex = r.code !== 2;
        const result = r.stdout.trim() ? JSON.parse(r.stdout) : null;
        if (result?.rateLimits) this.codex = { at: Date.now() / 1000, result };
      } catch (_) {
        // Keeps the last answer; it goes dim once old. A shell that would not
        // start at all: no section until it does.
        if (this.has.codex == null) this.has.codex = false;
      }
      cx.notify();
    });
  }

  claudeSection(now) {
    const w = this.claude?.windows ?? {};
    const rows = Object.keys(CLAUDE).filter((k) => w[k])
      .map((k) => row(k, CLAUDE[k].label, CLAUDE[k].length, w[k].used, w[k].resets, now));
    const updated = this.claude?.updated;
    return { name: "Claude", icon: "icons/claude.svg", plan: this.plan, rows, updated, stale: !updated || now - updated > CLAUDE_STALE,
      empty: "no usage yet (comes with a reply)" };
  }

  codexSection(now) {
    const rl = this.codex?.result?.rateLimits;
    const rows = ["primary", "secondary"].filter((k) => rl?.[k]).map((k) => {
      const w = rl[k];
      return row(`codex-${k}`, windowLabel(w.windowDurationMins), w.windowDurationMins * 60, w.usedPercent, w.resetsAt, now);
    });
    const updated = this.codex?.at;
    return { name: "Codex", icon: "icons/codex.svg", plan: rl?.planType, rows, updated,
      stale: !updated || now - updated > CODEX_STALE, empty: "no answer from codex" };
  }

  color(t, used) {
    return used >= 90 ? t.ansi1 : used >= 70 ? t.ansi3 : t.ansi2;
  }

  bar(t, r, width) {
    const fill = Math.max(0, Math.min(1, r.used / 100)) * width;
    let el = div().relative().w(width).h(5).rounded(3).bg(t.border)
      .child(div().absolute().left(0).top(0).h(5).w(fill).rounded(3).bg(this.color(t, r.used)));
    if (r.elapsed != null) {
      const x = Math.max(0, Math.min(width - 1, r.elapsed * width));
      el = el.child(div().absolute().top(-2).left(x).w(1).h(9).bg(t.muted));
    }
    return el;
  }

  // When it resets: within a day, how long until then; later, the day and time.
  until(r, now) {
    if (!r.resets) return "";
    return r.resets - now < 86400 ? `↻ ${span(r.resets - now)}` : `↻ ${resetLabel(r.resets, now)}`;
  }

  tip(s, r, now) {
    let tip = `${s.name} ${r.label}: ${Math.round(r.used)}% used`;
    if (r.resets) tip += `, resets ${resetLabel(r.resets, now)} (in ${span(r.resets - now)})`;
    if (r.elapsed != null) tip += `; ${Math.round(r.elapsed * 100)}% of the window gone by`;
    return tip;
  }

  section(t, s, now) {
    // label | bar | percent | reset, the bar taking what the rest leaves.
    const barWidth = Math.max(30, this.width - 28 - 26 - 32 - 76 - 18);
    const head = h_flex().items_center().justify_between().text_size(10.5).text_color(t.dim)
      // Herdr's own icons for the two, as in its agents list; the name on hover.
      .child(h_flex().id(`u-head-${s.name}`).gap(6).items_center().tooltip(s.name)
        .child(image(s.icon).size(13).flex_none())
        .when(Boolean(s.plan), (el) => el.child(div().child(s.plan))))
      .when(s.stale && Boolean(s.updated), (el) => el.child(div().id(`u-stale-${s.name}`)
        .tooltip(`No new ${s.name} numbers lately`).child(`${span(now - s.updated)} ago`)));
    if (!s.rows.length) return v_flex().gap(4).child(head).child(div().text_color(t.dim).truncate().child(s.empty));
    return v_flex().gap(4).child(head).children(s.rows.map((r) =>
      h_flex().id(`u-${r.key}`).items_center().gap(6).tooltip(this.tip(s, r, now))
        .when(s.stale, (el) => el.opacity(0.55))
        .child(div().w(26).flex_none().truncate().child(r.label))
        .child(this.bar(t, r, barWidth))
        .child(div().w(32).flex_none().text_color(this.color(t, r.used)).child(`${Math.round(r.used)}%`))
        .child(div().w(76).flex_none().text_color(t.dim).truncate().child(this.until(r, now)))));
  }

  // On quit, and when the layout drops this mod. The save takes seconds and the
  // app waits 250ms at most, but a command already started runs on.
  async close(_cx) {
    if (checking() || window()?.platform === "windows") return;
    await exec("zsh", [`${home()}/.dotfiles/shell/_tools/herdr/hdsessions.sh`, "save", "--auto"], { timeout: 60000 });
  }

  render() {
    const t = theme();
    const now = Math.floor(Date.now() / 1000);
    // Only the clients this machine has.
    const sections = [
      this.has.claude && this.claudeSection(now),
      this.has.codex && this.codexSection(now),
    ].filter(Boolean);
    const narrow = this.width < 160;
    const root = v_flex().id("usage-root").size_full().justify_center().gap(8)
      .px(narrow ? 6 : 14).bg(t.chrome).border_t(1).border_color(t.border)
      .text_size(11.5).text_color(t.muted)
      .on_size_change((size, cx) => { if (size.width !== this.width) { this.width = size.width; cx.notify(); } });

    if (narrow) {
      // The tighter of each plan's windows.
      return root.items_center().children(sections.filter((s) => s.rows.length).map((s) => {
        const r = s.rows.reduce((a, b) => (b.used > a.used ? b : a));
        return div().id(`u-${s.name}`).tooltip(this.tip(s, r, now))
          .text_color(s.stale ? t.dim : this.color(t, r.used)).child(h_flex().gap(4).items_center().child(image(s.icon).size(11).flex_none()).child(`${Math.round(r.used)}%`));
      }));
    }
    if (!sections.length) {
      const known = this.has.claude != null && this.has.codex != null;
      return root.text_color(t.dim).child(known ? "no Claude Code or Codex here" : "");
    }
    return root.children(sections.map((s) => this.section(t, s, now)));
  }
}

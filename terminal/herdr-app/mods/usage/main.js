// usage: how much of the Claude plan's limits is used, at the foot of the
// sidebar. One row per window (5h, 7d, and per model when Claude Code sends
// them): a bar, the percentage, and when it resets. A thin mark on the bar is
// how much of the window has gone by: a bar past its mark is ahead of pace.
//
// The numbers come from ~/.cache/claude-usage.json, which Claude Code's status
// line (shell/_tools/claude/statusline.sh) writes from the rate_limits it gets
// with every reply. Nothing here reads a credential or reaches the network.
// Narrower than 160px (the folded sidebar), only the percentages show.
import { View, div } from "gpui-kit";
import { h_flex, v_flex } from "gpui-base";
import { checking, home, readTextFile, theme } from "herdr";

const WINDOWS = {
  five_hour: { label: "5h", length: 5 * 3600 },
  seven_day: { label: "7d", length: 7 * 86400 },
  seven_day_opus: { label: "Opus", length: 7 * 86400 },
  seven_day_sonnet: { label: "Sonnet", length: 7 * 86400 },
};
const DAYS = ["dom", "seg", "ter", "qua", "qui", "sex", "sáb"];
const STALE = 30 * 60;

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

export default class Usage extends View {
  init(_props, cx) {
    this.data = null;
    this.width = 240;
    if (checking()) return;
    this.load(cx);
    cx.timer.every(15000, (cx) => this.load(cx));
  }

  load(cx) {
    cx.spawn(async (cx) => {
      try {
        const text = await readTextFile(`${home()}/.cache/claude-usage.json`);
        this.data = text ? JSON.parse(text) : null;
      } catch (_) {
        this.data = null;
      }
      cx.notify();
    });
  }

  // The windows to show, in a fixed order; one past its reset is back at 0.
  rows(now) {
    const w = this.data?.windows ?? {};
    return Object.keys(WINDOWS).filter((k) => w[k]).map((k) => {
      const { used, resets } = w[k];
      const over = resets && resets <= now;
      const elapsed = resets && !over ? 1 - (resets - now) / WINDOWS[k].length : null;
      return { key: k, ...WINDOWS[k], used: over ? 0 : used, resets: over ? null : resets, elapsed };
    });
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

  tip(r, now) {
    let s = `${r.label}: ${Math.round(r.used)}% used`;
    if (r.resets) s += `, resets ${resetLabel(r.resets, now)} (in ${span(r.resets - now)})`;
    if (r.elapsed != null) s += `; ${Math.round(r.elapsed * 100)}% of the window gone by`;
    return s;
  }

  render() {
    const t = theme();
    const now = Math.floor(Date.now() / 1000);
    const rows = this.rows(now);
    const stale = !this.data?.updated || now - this.data.updated > STALE;
    const narrow = this.width < 160;
    const root = v_flex().id("usage-root").size_full().justify_center().gap(5)
      .px(narrow ? 6 : 14).bg(t.chrome).border_t(1).border_color(t.border)
      .text_size(11.5).text_color(t.muted)
      .on_size_change((size, cx) => { if (size.width !== this.width) { this.width = size.width; cx.notify(); } });

    if (!rows.length) {
      return root.child(div().text_color(t.dim).truncate()
        .child(narrow ? "–" : "Claude: no usage yet (comes with a reply)"));
    }

    if (narrow) {
      return root.items_center().children(rows.slice(0, 2).map((r) =>
        div().id(`u-${r.key}`).tooltip(this.tip(r, now)).text_color(stale ? t.dim : this.color(t, r.used))
          .child(`${Math.round(r.used)}%`)));
    }

    // label | bar | percent | reset, the bar taking what the rest leaves.
    const barWidth = Math.max(30, this.width - 28 - 26 - 32 - 76 - 18);
    const head = h_flex().items_center().justify_between().text_size(10.5).text_color(t.dim)
      .child(div().font_semibold().child("CLAUDE"))
      .when(stale, (el) => el.child(div().id("u-stale")
        .tooltip("No Claude Code reply has brought new numbers lately")
        .child(this.data?.updated ? `${span(now - this.data.updated)} ago` : "")));
    return root.child(head).children(rows.map((r) =>
      h_flex().id(`u-${r.key}`).items_center().gap(6).tooltip(this.tip(r, now))
        .when(stale, (el) => el.opacity(0.55))
        .child(div().w(26).flex_none().truncate().child(r.label))
        .child(this.bar(t, r, barWidth))
        .child(div().w(32).flex_none().text_color(this.color(t, r.used)).child(`${Math.round(r.used)}%`))
        .child(div().w(76).flex_none().text_color(t.dim).truncate().child(this.until(r, now)))));
  }
}

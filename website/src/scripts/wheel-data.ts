// The HUD as the app draws it: geometry from Rota/ExplorerAppearance.swift and
// AppExplorer.swift (Starburst Air), in the app's points with the centre at
// 0 0. Shared by the Astro components (static first paint) and the scripts.

export type Icon =
  | { symbol: keyof typeof symbols }
  | { app: keyof typeof apps }
  | { frame: [number, number, number, number] }
  | { site: [letter: string, color: string] };

export type Tile = {
  label: string;
  icon: Icon;
  /** Chrome profile name, drawn under a tab's title. */
  profile?: string;
  /** The app you are in: orange outline and badge. */
  active?: boolean;
  /** Opens another wheel. */
  opens?: WheelId;
  /** What the demo reports when the tile runs. */
  result?: string;
};
export type WheelId = "main" | "windows" | "recent" | "tabs" | "slack" | "media" | "actions" | "places" | "work";
export type Wheel = { name: string; summary: string; tiles: (Tile | null)[] };

// Drawn on the app's 42 pt symbol box at the 0.55 scale it uses inside a tile.
export const symbols = {
  windows: '<rect x="-10.4" y="-8" width="20.8" height="16" rx="2.4"/><path d="M0-8V8M-10.4 0H10.4"/>',
  recent:
    '<path d="M-9.1-2.2A9.4 9.4 0 1 1-7.4 5.9M0-5.4V.5L3.3 4.4"/><path class="f" d="M-12.3-1.6H-6L-9.2 2.8z"/>',
  folder:
    '<path class="f" d="M-10.2-3.6V-6a2.2 2.2 0 0 1 2.2-2.2h3.6c.8 0 1.3.2 1.9.7l.9.7c.5.4 1 .6 1.7.6H8A2.2 2.2 0 0 1 10.2-4v.4zM-10.2-2.4H10.2v8.2A2.2 2.2 0 0 1 8 8H-8a2.2 2.2 0 0 1-2.2-2.2z"/>',
  speaker: '<path class="f" d="M-9.2-2.9H-6L-.9-6.8V6.8L-6 2.9h-3.2z"/><path d="M2.4-2.8a4.4 4.4 0 0 1 0 5.6M5.6-5.4a8.6 8.6 0 0 1 0 10.8"/>',
  keyboard:
    '<rect x="-10" y="-6.2" width="20" height="12.4" rx="1.9"/><path stroke-dasharray="1.5 1.35" d="M-7.3-3H7.8M-7.3 0H7.8"/><path d="M-4.4 3.2h8.8"/>',
  number: '<path d="M-2.2-7.2-4.8 7.2M4.8-7.2 2.2 7.2M-5.9-2.6H6.6M-6.6 2.6H5.9"/>',
  playpause: '<path class="f" d="M-9.6-6.2v12.4L.6 0zM3-6h2.4V6H3zM7.6-6H10V6H7.6z"/>',
  next: '<path class="f" d="M-8-5.8V5.8L.2 0zM.2-5.8V5.8L8 0zM8-5.8h1.8V5.8H8z"/>',
  previous: '<path class="f" d="M8-5.8V5.8L-.2 0zM-.2-5.8V5.8L-8 0zM-8-5.8h-1.8V5.8H-8z"/>',
  volumeUp:
    '<path class="f" d="M-10.6-2.9h3.2l5.1-3.9V6.8l-5.1-3.9h-3.2z"/><path d="M.6-2.6a4 4 0 0 1 0 5.2M3.6-5a8 8 0 0 1 0 10M6.7-7.2a11.6 11.6 0 0 1 0 14.4"/>',
  volumeDown: '<path class="f" d="M-7.2-2.9H-4L1.1-6.8V6.8L-4 2.9h-3.2z"/><path d="M4.2-2.8a4.4 4.4 0 0 1 0 5.6"/>',
  mute: '<path class="f" d="M-7.2-2.9H-4L1.1-6.8V6.8L-4 2.9h-3.2z"/><path d="M-9-8 8 8"/>',
} as const;

const tile = (fill: string, art: string) => `<rect class="app" x="-9.7" y="-9.7" width="19.4" height="19.4" rx="4.5" fill="${fill}"/>${art}`;
/** App tiles show the app's own icon in Rota. These are plain stand-ins. */
export const apps = {
  browser: tile("#f3f5f7", '<circle class="app" r="7.6" fill="#2293ee"/><path class="app" fill="#fff" d="M-1.5-1.5 5-5 1.5 1.5z"/><path class="app" fill="#ff5147" d="M-1.5-1.5 1.5 1.5-5 5z"/>'),
  mail: tile("#2f8ff5", '<rect class="app" x="-6.6" y="-4.6" width="13.2" height="9.2" rx="1.5" fill="#fff"/><path d="M-6-4 0 .9 6-4" stroke="#2f8ff5" stroke-width="1"/>'),
  calendar: tile("#fbfbfb", '<path class="app" fill="#f0483e" d="M-9.7-5.2a4.5 4.5 0 0 1 4.5-4.5H5.2a4.5 4.5 0 0 1 4.5 4.5v1.1H-9.7z"/><path stroke="#55585e" stroke-width="1.7" stroke-dasharray="1.7 2" d="M-5.4 0H6M-5.4 4.4H2"/>'),
  notes: tile("#fbfbfb", '<path class="app" fill="#ffcc1c" d="M-9.7-5.2a4.5 4.5 0 0 1 4.5-4.5H5.2a4.5 4.5 0 0 1 4.5 4.5v1H-9.7z"/><path stroke="#c9cbd0" stroke-width=".7" d="M-7-.6H7M-7 2.6H7M-7 5.8H7"/>'),
  terminal: tile("#1d1f23", '<path stroke="#e8eaee" stroke-width="1.4" d="M-6-3.8-2.6-.8-6 2.2M-1 2.8h5"/>'),
  messages: tile("#36cc57", '<path class="app" fill="#fff" d="M0-5.8c4 0 7 2.3 7 5.3S4 4.8 0 4.8c-.8 0-1.5-.1-2.2-.3L-5.4 6l.8-2.7C-6.1 2.3-7 1-7-.5c0-3 3-5.3 7-5.3z"/>'),
  music: tile("#fa3c55", '<path stroke="#fff" stroke-width="1.3" d="M-2.4 4.3v-8.6L4.6-6V2.8"/><circle class="app" cx="-4" cy="4.3" r="2" fill="#fff"/><circle class="app" cx="3" cy="2.9" r="2" fill="#fff"/>'),
  files: tile("#3aa6f7", '<path class="app" fill="#fff" d="M-6.2-4.6h4.2l1.5 1.5h6.7v7.7H-6.2z"/>'),
} as const;

const s = (symbol: keyof typeof symbols): Icon => ({ symbol });
const app = (name: keyof typeof apps): Icon => ({ app: name });
const frame = (label: string, left: number, top: number, width: number, height: number, result: string): Tile => ({
  label,
  icon: { frame: [left, top, width, height] },
  result: `The front window takes the ${result}.`,
});
const key = (label: string): Tile => ({ label, icon: s("keyboard") });
const tab = (label: string, letter: string, color: string, profile = "Work"): Tile => ({ label, icon: { site: [letter, color] }, profile });
const channel = (label: string): Tile => ({ label, icon: s("number"), result: `Slack opens #${label}.` });

/** Every wheel starts at twelve o'clock and runs clockwise, like ExplorerSlot. */
export const wheels: Record<WheelId, Wheel> = {
  main: {
    name: "Main",
    summary: "Yours to arrange: apps, websites, folders, macros and other wheels, two to sixteen tiles.",
    tiles: [
      { label: "Safari", icon: app("browser"), result: "Safari comes to the front." },
      { label: "Windows", icon: s("windows"), opens: "windows" },
      { label: "Recent apps", icon: s("recent"), opens: "recent" },
      { label: "Work", icon: s("folder"), opens: "work" },
      { label: "Media", icon: s("speaker"), opens: "media" },
      { label: "Screenshot", icon: s("keyboard"), result: "The macro sends ⇧⌘4." },
      channel("design"),
      { label: "Notes", icon: app("notes"), active: true, result: "Notes comes to the front." },
    ],
  },
  windows: {
    name: "Window Manager",
    summary: "Halves, thirds, quarters, full screen, minimize and close.",
    tiles: [
      frame("Top", 0, 0, 100, 50, "top half"),
      frame("Top right", 50, 0, 50, 50, "top right quarter"),
      frame("Right", 50, 0, 50, 100, "right half"),
      frame("Bottom right", 50, 50, 50, 50, "bottom right quarter"),
      frame("Bottom", 0, 50, 100, 50, "bottom half"),
      frame("Bottom left", 0, 50, 50, 50, "bottom left quarter"),
      frame("Left", 0, 0, 50, 100, "left half"),
      frame("Top left", 0, 0, 50, 50, "top left quarter"),
    ],
  },
  recent: {
    name: "Recent Apps",
    summary: "Running apps, most recently used first.",
    tiles: (
      [
        ["Notes", "notes"],
        ["Safari", "browser"],
        ["Mail", "mail"],
        ["Calendar", "calendar"],
        ["Terminal", "terminal"],
        ["Messages", "messages"],
        ["Music", "music"],
        ["Files", "files"],
      ] as const
    ).map(([label, icon], i) => ({ label, icon: app(icon), active: i === 0, result: `${label} comes to the front.` })),
  },
  tabs: {
    name: "Google Chrome Tabs",
    summary: "Open Chrome tabs with their icons and profile names. Choosing one focuses the tab you already have.",
    tiles: [
      tab("Inbox (3)", "M", "#e5533d"),
      tab("Q4 plan", "D", "#3a7bf0"),
      tab("PR #482", "G", "#5b6470"),
      tab("Roadmap", "R", "#7a5cf0"),
      tab("Flights", "F", "#12967a", "Home"),
      tab("Recipes", "R", "#e08a1e", "Home"),
      tab("Invoices", "I", "#2c9bb8"),
      tab("Weather", "W", "#4aa3ef", "Home"),
    ],
  },
  slack: {
    name: "Slack Channels",
    summary: "Your most-used Slack channels, most active first.",
    tiles: ["design", "general", "deploys", "support", "launch", "eng", "sales", "random"].map(channel),
  },
  media: {
    name: "Media Controls",
    summary: "Play, pause, skip, volume and mute, while your work stays in front.",
    tiles: [
      { label: "Volume up", icon: s("volumeUp"), result: "The volume goes up a step." },
      { label: "Play / pause", icon: s("playpause"), result: "Playback toggles." },
      { label: "Next track", icon: s("next"), result: "Skips to the next track." },
      null,
      { label: "Volume down", icon: s("volumeDown"), result: "The volume goes down a step." },
      null,
      { label: "Previous track", icon: s("previous"), result: "Back to the previous track." },
      { label: "Mute / unmute", icon: s("mute"), result: "Sound mutes." },
    ],
  },
  actions: {
    name: "Actions",
    summary: "Copy, paste, undo, redo, find and save in the app you are in.",
    tiles: ["Copy", "Paste", "Cut", "Select All", "Undo", "Redo", "Find", "Save"].map(key),
  },
  places: {
    name: "Recent Apps & Tabs",
    summary: "Apps, Chrome tabs and Slack channels in one list, most recently used first.",
    tiles: [
      { label: "Notes", icon: app("notes"), active: true },
      tab("PR #482", "G", "#5b6470"),
      channel("deploys"),
      { label: "Mail", icon: app("mail") },
      tab("Q4 plan", "D", "#3a7bf0"),
      { label: "Calendar", icon: app("calendar") },
      channel("design"),
      { label: "Terminal", icon: app("terminal") },
    ],
  },
  work: {
    name: "Work",
    summary: "A wheel inside a wheel, for one kind of work.",
    tiles: [
      { label: "Mail", icon: app("mail"), result: "Mail comes to the front." },
      { label: "Calendar", icon: app("calendar"), result: "Calendar comes to the front." },
      { label: "Terminal", icon: app("terminal"), result: "Terminal comes to the front." },
      { label: "Start work", icon: s("keyboard"), result: "The macro opens Mail, then Calendar." },
      channel("deploys"),
      { label: "Q4 plan", icon: { site: ["D", "#3a7bf0"] }, result: "The Q4 plan page opens in your browser." },
    ],
  },
};

// Geometry
export const RADIUS = 152;
const OUTER = 139;
const CORNER = 10;
const innerRadius = (depth: number) => 74 + Math.min(5, depth) * 9;
const rad = (degrees: number) => (degrees * Math.PI) / 180;
export const slotAngle = (index: number, count: number) => -90 + (index * 360) / count;
const n = (value: number) => String(Math.round(value * 100) / 100);
const xy = (degrees: number, radius: number, cx = 0, cy = 0) =>
  `${n(cx + radius * Math.cos(rad(degrees)))} ${n(cy + radius * Math.sin(rad(degrees)))}`;

/** ExplorerGlassLens: an annular wedge with four rounded corners. */
function wedge(angle: number, inner: number, outer: number, half: number): string {
  const r = Math.min(CORNER, (outer - inner) / 2 - 0.5);
  const lead = angle - half;
  const trail = angle + half;
  const outerInset = (Math.asin(Math.min(1, r / (outer - r))) * 180) / Math.PI;
  const innerInset = (Math.asin(Math.min(1, r / (inner + r))) * 180) / Math.PI;
  const around = (deg: number, radius: number, towards: number) =>
    xy(towards, r, radius * Math.cos(rad(deg)), radius * Math.sin(rad(deg)));
  const arc = `A${n(r)} ${n(r)} 0 0 1 `;
  return (
    `M${xy(lead + outerInset, outer)}A${outer} ${outer} 0 0 1 ${xy(trail - outerInset, outer)}` +
    `${arc}${around(trail - outerInset, outer - r, trail + 90)}L${around(trail - innerInset, inner + r, trail + 90)}` +
    `${arc}${xy(trail - innerInset, inner)}A${inner} ${inner} 0 0 0 ${xy(lead + innerInset, inner)}` +
    `${arc}${around(lead + innerInset, inner + r, lead - 90)}L${around(lead + outerInset, outer - r, lead - 90)}` +
    `${arc}${xy(lead + outerInset, outer)}Z`
  );
}
export const tilePath = (index: number, count: number, depth = 0) =>
  wedge(slotAngle(index, count), innerRadius(depth), OUTER, 180 / count - 3.5);
/** The lens at twelve o'clock; it is rotated to the lit tile. */
export const lensPath = (count: number, depth = 0) => tilePath(0, count, depth);

/** The hit area is wider than the tile, as in the app: no gaps to miss. */
function hitPath(index: number, count: number): string {
  const middle = slotAngle(index, count);
  const half = 180 / count;
  return `M${xy(middle - half, 34)}L${xy(middle - half, 150)}A150 150 0 0 1 ${xy(middle + half, 150)}L${xy(middle + half, 34)}Z`;
}

/** One finished level leaves a thin ring with the direction taken lit. */
function crumbs(index: number, count: number, level: number): string {
  const inner = 35 + level * 9;
  const outer = inner + 6;
  const half = 180 / count - 2;
  return Array.from({ length: count }, (_, i) => {
    const m = slotAngle(i, count);
    const lit = i === index ? ' class="on"' : "";
    return `<path${lit} d="M${xy(m - half, inner)}L${xy(m - half, outer)}L${xy(m, outer)}L${xy(m + half, outer)}L${xy(m + half, inner)}A${inner} ${inner} 0 0 0 ${xy(m - half, inner)}Z"/>`;
  }).join("");
}

/** The shorter way round from the lens's current angle to a tile's. */
export function nearestAngle(current: number, target: number): number {
  let delta = (target - current) % 360;
  if (delta > 180) delta -= 360;
  if (delta < -180) delta += 360;
  return current + delta;
}

/** ExplorerSlot.classify, without its 1.5° neutral seam. */
export const slotTowards = (dx: number, dy: number, count: number) =>
  Math.round((((Math.atan2(dy, dx) * 180) / Math.PI + 450) % 360) / (360 / count)) % count;

const escape = (text: string) => text.replace(/&/g, "&amp;").replace(/</g, "&lt;");

function iconMarkup(icon: Icon): string {
  if ("symbol" in icon) return symbols[icon.symbol];
  if ("app" in icon) return apps[icon.app];
  if ("site" in icon)
    return `<rect class="app" x="-9.7" y="-9.7" width="19.4" height="19.4" rx="4.5" fill="${icon.site[1]}"/><text class="letter" y="4.6">${icon.site[0]}</text>`;
  const [left, top, width, height] = icon.frame;
  return (
    '<rect class="screen" x="-11.5" y="-8.2" width="23" height="16.4" rx="2.2"/>' +
    `<rect class="f" x="${n(-10.4 + 0.231 * left)}" y="${n(-7.1 + 0.164 * top)}" width="${n(0.231 * width - 2.2)}" height="${n(0.164 * height - 2.2)}" rx="1.1"/>`
  );
}

const hubs = {
  mic: '<path class="f" d="M0-14.5a2.5 2.5 0 0 1 2.5 2.5v4a2.5 2.5 0 0 1-5 0v-4A2.5 2.5 0 0 1 0-14.5z"/><path d="M-4.7-8.5v.7a4.7 4.7 0 0 0 9.4 0v-.7M0-3v2.2M-2.7-.8h5.4"/>',
  back: '<path d="M-2.4-12-6-8.6l3.6 3.4M-5.7-8.6H2.6a3.7 3.7 0 0 1 0 7.4H-.3"/>',
  playpause: '<path class="f" d="M-7-11.5v9.6L.2-6.7zM2.2-11.5H4v9.6H2.2zM5.6-11.5h1.8v9.6H5.6z"/>',
  close: '<path d="M-4.6-11.4 4.6-2.2M4.6-11.4-4.6-2.2"/>',
};

export type HudState = {
  wheel: WheelId;
  /** Tile taken on the level above, when this wheel is nested. */
  from?: { index: number; count: number };
  /** Tile under the lens, or -1. */
  lit?: number;
  /** Two to sixteen slots. Slots past the wheel's own tiles are empty. */
  count?: number;
  /** Pointer targets, for the wheel you can use. */
  hits?: boolean;
};

export const tileCount = (wheel: WheelId) => wheels[wheel].tiles.length;

/** Everything on the glass disk, for a viewBox of -152 -152 304 304. */
export function hudMarkup({ wheel, from, lit = -1, count = wheels[wheel].tiles.length, hits = false }: HudState): string {
  const tiles = Array.from({ length: count }, (_, i) => wheels[wheel].tiles[i] ?? null);
  // Past eight tiles the app moves them out and shrinks them.
  const dense = count > 8;
  const radius = dense ? 128 : 116;
  const depth = from ? 1 : 0;
  const lens = lensPath(count, depth);
  const spot = (index: number) => {
    const a = rad(slotAngle(index, count));
    return `${n(radius * Math.cos(a))} ${n(radius * Math.sin(a))})${dense ? ` scale(.78)` : ""}`;
  };
  const face = tiles
    .map((item, i) => {
      if (!item) return `<g class="t empty" transform="translate(${spot(i)}"><path d="M-4.5-4H4.5M0-8.5v9"/></g>`;
      const words = item.label.length > 12 && item.label.includes(" ") ? item.label.split(/ (?=\S+$)/) : [item.label];
      // Centre icon (24) + 3 + text rows, like the app's VStack.
      const rows = words.length * 12 + (item.active ? 13.5 : item.profile ? 11 : 0);
      const top = -(27 + rows) / 2;
      let text = "";
      words.forEach((word, row) => (text += `<text y="${n(top + 36.3 + row * 12)}">${escape(word)}</text>`));
      const below = top + 27 + words.length * 12;
      if (item.profile) text += `<text class="profile" y="${n(below + 8.5)}">${item.profile}</text>`;
      if (item.active)
        text += `<rect class="badge" x="-19" y="${n(below + 2.5)}" width="38" height="11" rx="5.5"/><text class="active" y="${n(below + 10.4)}">ACTIVE</text>`;
      return `<g class="t" transform="translate(${spot(i)}"><g transform="translate(0 ${n(top + 12)})">${iconMarkup(item.icon)}</g>${text}</g>`;
    })
    .join("");
  // The app's rules: voice at the top, a way back inside, close on other HUDs.
  const hub = from ? (wheel === "media" ? "playpause" : "back") : wheel === "main" ? "mic" : "close";
  return (
    `<g class="lens${lit >= 0 ? " on" : ""}" style="--turn:${n((Math.max(0, lit) * 360) / count)}deg">` +
    `<path class="lens-glow" d="${lens}"/><path class="lens-body" d="${lens}"/><path class="lens-edge" d="${lens}"/></g>` +
    `<g class="sectors">${tiles.map((item, i) => `<path${item ? (item.active ? ' class="active"' : "") : ' class="off"'} d="${tilePath(i, count, depth)}"/>`).join("")}</g>` +
    (from ? `<g class="crumbs">${crumbs(from.index, from.count, 0)}</g>` : "") +
    face +
    `<circle class="hub" r="27"/><g class="hub-icon">${hubs[hub]}</g><text class="level" y="14.5">0${depth + 1}</text>` +
    (hits ? `<g class="hits">${tiles.map((item, i) => (item ? `<path data-i="${i}" d="${hitPath(i, count)}"/>` : "")).join("")}<circle data-hub r="33"/></g>` : "")
  );
}

/** HUDMapProjection: where a HUD x to the right and y above the current one is drawn. */
export function project(x: number, y: number) {
  const scale = 1 / (1 + 0.8 * (x * x + y * y));
  return {
    x: Math.tanh(x * Math.LN2) * 475,
    y: -Math.tanh(y * Math.LN2) * 385,
    scale,
    opacity: 0.76 + 0.24 * scale,
    shade: 0.18 * (1 - scale),
  };
}

/** The HUDs on the home page's map, with x to the right and y up. */
export const map: { wheel: WheelId; x: number; y: number }[] = [
  { wheel: "slack", x: -1, y: 1 },
  { wheel: "windows", x: 0, y: 1 },
  { wheel: "work", x: 1, y: 1 },
  { wheel: "recent", x: -1, y: 0 },
  { wheel: "main", x: 0, y: 0 },
  { wheel: "tabs", x: 1, y: 0 },
  { wheel: "actions", x: -1, y: -1 },
  { wheel: "media", x: 0, y: -1 },
  { wheel: "places", x: 1, y: -1 },
];

/**
 * The hero's space, in hundredths of the scene's width, y down. CSS places the
 * HUD, the pad and the windows with the same numbers three.js uses, so the two
 * line up without measuring anything.
 */
export const space = {
  perspective: 170,
  height: 100,
  /** The canvas and its still image reach past the scene so glows are not cut. */
  bleed: 14,
  hud: { size: 64, y: -15, z: 6, tilt: 9 },
  pad: { width: 62, height: 42, radius: 4.5, y: 31, z: 10, tilt: 62 },
  windows: { width: 92, height: 58, y: -17, z: -26, tilt: 4 },
};

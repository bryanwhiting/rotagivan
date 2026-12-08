// The home page's wheel: what each tile says, what choosing it shows, and the
// geometry of the app's "Air" HUD theme (Rota/ExplorerAppearance.swift).
// A tile with `children` opens another wheel, like a nested HUD in the app.
// Shared by Wheel.astro (first paint) and wheel.ts (interaction).
export type Tile = {
  label: string;
  /** 24x24 stroke icon path (SF Symbols-like, drawn in the HUD's glass blue). */
  icon?: string;
  title?: string;
  body?: string;
  /** What the demo reports when a leaf tile is chosen. */
  result?: string;
  paid?: boolean;
  /** Window frame in percent of the desk: left, top, width, height. */
  frame?: [number, number, number, number];
  children?: Tile[];
};

export const intro = {
  title: "Try it here",
  body: "Point at a tile and click, or press 1 to 8. Some tiles open another wheel, the way nested HUDs do in the app.",
};

export const closed = {
  title: "Wheel closed",
  body: "In Rota, your next tap opens it again wherever the pointer is. Here, click the desktop.",
};

const icons = {
  apps: "M4.5 4.5h5.5V10H4.5zM14 4.5h5.5V10H14zM4.5 14H10v5.5H4.5zM14 14h5.5v5.5H14z",
  windows: "M3.5 5.5h17v13h-17zM12 5.5v13",
  tabs: "M3.5 9.5h17v9h-17zM3.5 9.5V6.5h6.5l1.6 3M12.5 6.5h4.5l1.5 3",
  slack: "M9.5 4 7.5 20M16.5 4l-2 16M4.5 9h16M3.5 15h16",
  macros: "M13 3 5.5 13.5h5.8L10.5 21 18.5 10.5h-5.8z",
  voice: "M4 10.5v3M8 7v10M12 4v16M16 7.5v9M20 10.5v3",
  media: "M8 5.5v13l10.5-6.5z",
  profiles: "M12 3.5 3.5 8 12 12.5 20.5 8zM3.5 12.5 12 17l8.5-4.5M3.5 16.5 12 21l8.5-4.5",
  compass: "M12 3.5a8.5 8.5 0 1 1 0 17 8.5 8.5 0 0 1 0-17zM15.5 8.5l-2 5-5 2 2-5z",
  mail: "M3.5 6h17v12h-17zM3.5 6l8.5 7 8.5-7",
  calendar: "M4 6h16v14H4zM4 10h16M8.5 3.5V7M15.5 3.5V7",
  notes: "M6 3.5h12v17H6zM9 8h6M9 11.5h6M9 15h4",
  terminal: "M3.5 5h17v14h-17zM7 9.5l3 2.5-3 2.5M12 15h5",
  folder: "M3.5 6.5h6l2 2h9v10h-17z",
  globe: "M12 3.5a8.5 8.5 0 1 1 0 17 8.5 8.5 0 0 1 0-17zM3.5 12h17M12 3.5c3 2.5 3 14.5 0 17M12 3.5c-3 2.5-3 14.5 0 17",
  hash: "M9.5 4 7.5 20M16.5 4l-2 16M4.5 9h16M3.5 15h16",
  keyboard: "M3 6.5h18v11H3zM6.5 10h1M10 10h1M13.5 10h1M17 10h.5M7 14h10",
  camera: "M3.5 7.5h4l1.5-2h6l1.5 2h4v11h-17zM12 10a3 3 0 1 1 0 6 3 3 0 0 1 0-6z",
  moon: "M18.5 14.5A7.5 7.5 0 0 1 9.5 5.5a7.5 7.5 0 1 0 9 9z",
  playpause: "M4.5 6v12l8-6zM15.5 6v12M19.5 6v12",
  next: "M5 6v12l8-6zM13 6v12l8-6z",
  volumeUp: "M4 9.5h3.5L12 5.5v13l-4.5-4H4zM15.5 9a4 4 0 0 1 0 6M18 6.5a7.5 7.5 0 0 1 0 11",
  volumeDown: "M4 9.5h3.5L12 5.5v13l-4.5-4H4zM15.5 9a4 4 0 0 1 0 6",
  briefcase: "M3.5 8h17v11h-17zM9 8V5.5h6V8M3.5 13h17",
  house: "M4 11 12 4.5l8 6.5M6 9.5V19.5h12V9.5M10 19.5v-5h4v5",
} as const;

export const root: Tile[] = [
  {
    label: "Apps",
    icon: icons.apps,
    title: "Apps and websites",
    body: "Put the apps and sites you open all day on the wheel. A tile can hold a whole group, so eight slots go a long way.",
    children: [
      { label: "Safari", icon: icons.compass, result: "Safari comes to the front." },
      { label: "Mail", icon: icons.mail, result: "Mail comes to the front." },
      { label: "Calendar", icon: icons.calendar, result: "Calendar comes to the front." },
      { label: "Notes", icon: icons.notes, result: "Notes comes to the front." },
      { label: "Terminal", icon: icons.terminal, result: "Terminal comes to the front." },
      { label: "Finder", icon: icons.folder, result: "Finder comes to the front." },
    ],
  },
  {
    label: "Windows",
    icon: icons.windows,
    title: "Window tiling",
    body: "Halves, thirds, quarters, fill the desktop or full screen. From a tile, or from a hotkey you assign.",
    children: [
      { label: "Left half", frame: [0, 0, 50, 100], result: "The front window takes the left half." },
      { label: "Right half", frame: [50, 0, 50, 100], result: "The front window takes the right half." },
      { label: "Top left", frame: [0, 0, 50, 50], result: "The front window takes the top left quarter." },
      { label: "Center third", frame: [33.33, 0, 33.34, 100], result: "The front window takes the center third." },
      { label: "Fill", frame: [0, 0, 100, 100], result: "The front window fills the desktop." },
    ],
  },
  {
    label: "Tabs",
    icon: icons.tabs,
    title: "Chrome tabs and bookmarks",
    body: "Your open Chrome tabs, most recent first, with favicons and profile names. Bookmarks too.",
    children: [
      { label: "PR #482", icon: icons.globe, result: "Chrome switches to the “PR #482” tab." },
      { label: "Inbox", icon: icons.mail, result: "Chrome switches to the “Inbox” tab." },
      { label: "Q4 plan", icon: icons.notes, result: "Chrome switches to the “Q4 plan” tab." },
      { label: "Flights", icon: icons.globe, result: "Chrome switches to the “Flights” tab." },
    ],
  },
  {
    label: "Slack",
    icon: icons.slack,
    title: "Slack channels",
    body: "Jump to a channel or a conversation without leaving what you are doing.",
    children: [
      { label: "general", icon: icons.hash, result: "Slack opens #general." },
      { label: "design", icon: icons.hash, result: "Slack opens #design." },
      { label: "deploys", icon: icons.hash, result: "Slack opens #deploys." },
    ],
  },
  {
    label: "Macros",
    icon: icons.macros,
    title: "Macros and hotkeys",
    body: "Chain keystrokes and app launches into a named macro. One organizer shows every key, gesture and conflict.",
    children: [
      { label: "Start work", icon: icons.briefcase, result: "Opens Slack and Calendar, then tiles them side by side." },
      { label: "Screenshot", icon: icons.camera, result: "Sends ⇧⌘4, then opens the screenshot in Preview." },
      { label: "Wrap up", icon: icons.moon, result: "Pauses the music and locks the screen." },
    ],
  },
  {
    label: "Voice",
    icon: icons.voice,
    title: "Voice mode",
    paid: true,
    body: "Say a short command. Rota matches it against your own actions and shows the best three.",
    result: "Heard “open Slack”. Matches: Slack, #general, Start work. Nothing runs until you confirm.",
  },
  {
    label: "Media",
    icon: icons.media,
    title: "Media controls",
    body: "Play, pause, skip and change the volume while your work stays in front.",
    children: [
      { label: "Play / pause", icon: icons.playpause, result: "Playback toggles." },
      { label: "Next", icon: icons.next, result: "Skips to the next track." },
      { label: "Volume up", icon: icons.volumeUp, result: "Volume goes up a step." },
      { label: "Volume down", icon: icons.volumeDown, result: "Volume goes down a step." },
    ],
  },
  {
    label: "Profiles",
    icon: icons.profiles,
    title: "Profiles and layers",
    body: "Keep a work setup and a home setup, each with its own HUDs, gestures and shortcuts.",
    children: [
      { label: "Work", icon: icons.briefcase, result: "Switches to the Work profile." },
      { label: "Home", icon: icons.house, result: "Switches to the Home profile." },
    ],
  },
];

// Geometry, in the app's points: the Air glass disk is 304 across (radius
// 152). Tiles and the selection lens share one rounded wedge from the inner
// radius to 139; the hub is 54 across. Slot 0 sits at twelve o'clock and the
// rest follow clockwise, as ExplorerSlot does.
export const SIZE = 304;
const C = SIZE / 2;
export const OUTER = 139;
export const HUB = 27;
const CORNER = 10;

/** ExplorerStarburstLayout.innerRadius(depth:) + 26, the Air tile's inner edge. */
export const innerRadius = (depth: number) => 48 + Math.max(0, Math.min(5, depth)) * 9 + 26;
/** Half the angular width of one tile, leaving the app's 3.5° margin each side. */
export const halfAngle = (count: number) => 180 / count - 3.5;
/** The middle of slot `index`, in degrees (0 = three o'clock, clockwise). */
export const slotAngle = (index: number, count: number) => -90 + (index * 360) / count;

const rad = (degrees: number) => (degrees * Math.PI) / 180;
const xy = (degrees: number, radius: number, cx = C, cy = C) =>
  `${(cx + radius * Math.cos(rad(degrees))).toFixed(2)} ${(cy + radius * Math.sin(rad(degrees))).toFixed(2)}`;

/**
 * ExplorerGlassLens: an annular wedge with all four corners rounded, so a
 * tile and the lens that lights it read as one soft pill.
 */
export function roundedSector(angle: number, inner: number, outer: number, half: number, corner = CORNER): string {
  const r = Math.max(0, Math.min(corner, (outer - inner) / 2 - 0.5));
  const lead = angle - half;
  const trail = angle + half;
  const outerInset = (Math.asin(Math.min(1, r / Math.max(1, outer - r))) * 180) / Math.PI;
  const innerInset = (Math.asin(Math.min(1, r / Math.max(1, inner + r))) * 180) / Math.PI;
  const corner1 = (deg: number, radius: number, towards: number) => {
    const a = rad(deg);
    return xy(towards, r, C + radius * Math.cos(a), C + radius * Math.sin(a));
  };
  return [
    `M${xy(lead + outerInset, outer)}`,
    `A${outer} ${outer} 0 0 1 ${xy(trail - outerInset, outer)}`,
    `A${r} ${r} 0 0 1 ${corner1(trail - outerInset, outer - r, trail + 90)}`,
    `L${corner1(trail - innerInset, inner + r, trail + 90)}`,
    `A${r} ${r} 0 0 1 ${xy(trail - innerInset, inner)}`,
    `A${inner} ${inner} 0 0 0 ${xy(lead + innerInset, inner)}`,
    `A${r} ${r} 0 0 1 ${corner1(lead + innerInset, inner + r, lead - 90)}`,
    `L${corner1(lead + outerInset, outer - r, lead - 90)}`,
    `A${r} ${r} 0 0 1 ${xy(lead + outerInset, outer)}`,
    "Z",
  ].join("");
}

/** One tile's wedge on a wheel of `count` tiles at nesting `depth`. */
export const tilePath = (index: number, count: number, depth = 0) =>
  roundedSector(slotAngle(index, count), innerRadius(depth), OUTER, halfAngle(count));

/** The lens, drawn at twelve o'clock; wheel.ts turns it to the lit tile. */
export const lensPath = (count: number, depth = 0) => roundedSector(-90, innerRadius(depth), OUTER, halfAngle(count));

/**
 * A breadcrumb ring segment: each completed level leaves a thin ring (radius
 * 35 + 9 per level, 6 deep) with the direction taken lit.
 */
export function crumbPath(index: number, count: number, level: number): string {
  const inner = 35 + level * 9;
  const outer = inner + 6;
  const middle = slotAngle(index, count);
  const half = 180 / count - 2;
  return `M${xy(middle - half, inner)}L${xy(middle - half, outer)}L${xy(middle, outer)}L${xy(middle + half, outer)}L${xy(middle + half, inner)}A${inner} ${inner} 0 0 0 ${xy(middle - half, inner)}Z`;
}

/** Centre of a tile's label, in percent of the wheel. */
export function tilePosition(index: number, count: number): { left: string; top: string } {
  const a = rad(slotAngle(index, count));
  const radius = count > 8 ? 128 : 116;
  return {
    left: `${(((C + radius * Math.cos(a)) / SIZE) * 100).toFixed(2)}%`,
    top: `${(((C + radius * Math.sin(a)) / SIZE) * 100).toFixed(2)}%`,
  };
}

/**
 * Which tile a pointer is aiming at, from its offset to the wheel's centre in
 * disk radii. Like the app, the direction decides; only the hub and the
 * space outside the disk aim at nothing.
 */
export function tileAt(dx: number, dy: number, count: number): number {
  const distance = Math.hypot(dx, dy);
  if (distance < (HUB + 4) / C || distance > 1.02) return -1;
  const degrees = ((Math.atan2(dy, dx) * 180) / Math.PI + 90 + 360) % 360;
  return Math.round(degrees / (360 / count)) % count;
}

/** The shorter way round from the lens's current angle to a tile's. */
export function nearestAngle(current: number, target: number): number {
  let delta = (target - current) % 360;
  if (delta > 180) delta -= 360;
  if (delta < -180) delta += 360;
  return current + delta;
}

/** A WindowTileIcon-like glyph for tiling tiles: the screen, with the target area filled. */
export function frameIcon(frame: [number, number, number, number]): string {
  const [left, top, width, height] = frame;
  const x = 3.5 + (17 * left) / 100;
  const y = 5.5 + (13 * top) / 100;
  const w = (17 * width) / 100;
  const h = (13 * height) / 100;
  const inset = 1.6;
  return `<path d="M3.5 5.5h17v13h-17z"/><rect x="${(x + inset).toFixed(2)}" y="${(y + inset).toFixed(2)}" width="${Math.max(1, w - inset * 2).toFixed(2)}" height="${Math.max(1, h - inset * 2).toFixed(2)}" rx="1" class="fill"/>`;
}

/** Inner SVG markup for a tile's icon. */
export function iconMarkup(tile: Tile): string {
  if (tile.frame) return frameIcon(tile.frame);
  return tile.icon ? `<path d="${tile.icon}"/>` : "";
}

/** Hub glyphs: xmark closes the top level, the U-turn goes back a level. */
export const hubIcons = {
  close: "M7 7l10 10M17 7 7 17",
  back: "M9 14 4.5 9.5 9 5M4.5 9.5H14a5.5 5.5 0 0 1 0 11h-3",
};

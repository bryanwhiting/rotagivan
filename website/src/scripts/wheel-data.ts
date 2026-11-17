// The wheel on the home page: what each tile says and what choosing it shows.
// A tile with `children` opens another wheel, like a nested HUD in the app.
// Shared by Wheel.astro (first paint) and wheel.ts (interaction).
export type Tile = {
  label: string;
  /** 24x24 stroke icon path, main wheel only. */
  icon?: string;
  title?: string;
  body?: string;
  /** What the demo reports when a leaf tile is chosen. */
  result?: string;
  paid?: boolean;
  /** Window frame in percent of the screen: left, top, width, height. */
  frame?: [number, number, number, number];
  children?: Tile[];
};

export const intro = {
  title: "Try it here",
  body: "Point at a tile and click, or press 1 to 8. Some tiles open another wheel, the way nested HUDs do in the app.",
};

export const root: Tile[] = [
  {
    label: "Apps",
    icon: "M4 4h6v6H4zM14 4h6v6h-6zM4 14h6v6H4zM14 14h6v6h-6z",
    title: "Apps and websites",
    body: "Put the apps and sites you open all day on the wheel. A tile can hold a whole group, so eight slots go a long way.",
    children: [
      { label: "Safari", result: "Safari comes to the front." },
      { label: "Mail", result: "Mail comes to the front." },
      { label: "Calendar", result: "Calendar comes to the front." },
      { label: "Notes", result: "Notes comes to the front." },
      { label: "Terminal", result: "Terminal comes to the front." },
      { label: "Finder", result: "Finder comes to the front." },
    ],
  },
  {
    label: "Windows",
    icon: "M3 5h18v14H3zM12 5v14",
    title: "Window tiling",
    body: "Halves, thirds, quarters, fill the desktop or full screen. From a tile, or from a hotkey you assign.",
    children: [
      { label: "Left half", frame: [0, 0, 50, 100], result: "The front window takes the left half." },
      { label: "Right half", frame: [50, 0, 50, 100], result: "The front window takes the right half." },
      { label: "Top left", frame: [0, 0, 50, 50], result: "The front window takes the top left quarter." },
      { label: "Center third", frame: [33.3, 0, 33.4, 100], result: "The front window takes the center third." },
      { label: "Fill", frame: [0, 0, 100, 100], result: "The front window fills the desktop." },
    ],
  },
  {
    label: "Tabs",
    icon: "M3 9h18v10H3zM3 9V6h7l2 3",
    title: "Chrome tabs and bookmarks",
    body: "Your open Chrome tabs, most recent first, with favicons and profile names. Bookmarks too.",
    children: [
      { label: "PR #482", result: "Chrome switches to the “PR #482” tab." },
      { label: "Inbox", result: "Chrome switches to the “Inbox” tab." },
      { label: "Q4 plan", result: "Chrome switches to the “Q4 plan” tab." },
      { label: "Flights", result: "Chrome switches to the “Flights” tab." },
    ],
  },
  {
    label: "Slack",
    icon: "M9 4 7 20M17 4l-2 16M4 9h17M3 15h17",
    title: "Slack channels",
    body: "Jump to a channel or a conversation without leaving what you are doing.",
    children: [
      { label: "#general", result: "Slack opens #general." },
      { label: "#design", result: "Slack opens #design." },
      { label: "#deploys", result: "Slack opens #deploys." },
    ],
  },
  {
    label: "Macros",
    icon: "M13 3 5 14h6l-1 7 8-11h-6z",
    title: "Macros and hotkeys",
    body: "Chain keystrokes and app launches into a named macro. One organizer shows every key, gesture and conflict.",
    children: [
      { label: "Start work", result: "Opens Slack and Calendar, then tiles them side by side." },
      { label: "Screenshot", result: "Sends ⇧⌘4, then opens the screenshot in Preview." },
      { label: "Wrap up", result: "Pauses the music and locks the screen." },
    ],
  },
  {
    label: "Voice",
    icon: "M4 10v4M8 6v12M12 3v18M16 7v10M20 10v4",
    title: "Voice mode",
    paid: true,
    body: "Say a short command. Rota matches it against your own actions and shows the best three.",
    result: "Heard “open Slack”. Matches: Slack, #general, Start work. Nothing runs until you confirm.",
  },
  {
    label: "Media",
    icon: "M7 4v16l13-8z",
    title: "Media controls",
    body: "Play, pause, skip and change the volume while your work stays in front.",
    children: [
      { label: "Play / pause", result: "Playback toggles." },
      { label: "Next", result: "Skips to the next track." },
      { label: "Volume up", result: "Volume goes up a step." },
      { label: "Volume down", result: "Volume goes down a step." },
    ],
  },
  {
    label: "Profiles",
    icon: "M12 3 3 8l9 5 9-5zM3 13l9 5 9-5",
    title: "Profiles and layers",
    body: "Keep a work setup and a home setup, each with its own HUDs, gestures and shortcuts.",
    children: [
      { label: "Work", result: "Switches to the Work profile." },
      { label: "Home", result: "Switches to the Home profile." },
    ],
  },
];

// Geometry, in a 400x400 viewBox. Tile 0 sits at twelve o'clock; the rest follow clockwise.
const CENTER = 200;
const OUTER = 194;
const INNER = 78;
const GAP = 2.2; // degrees between neighbouring tiles

const point = (radius: number, degrees: number) => {
  const a = (degrees * Math.PI) / 180;
  return [CENTER + radius * Math.cos(a), CENTER + radius * Math.sin(a)].map((v) => v.toFixed(2)).join(" ");
};

export function sectorPath(index: number, count: number): string {
  const step = 360 / count;
  const middle = -90 + index * step;
  const from = middle - step / 2 + GAP;
  const to = middle + step / 2 - GAP;
  const large = to - from > 180 ? 1 : 0;
  return `M${point(OUTER, from)} A${OUTER} ${OUTER} 0 ${large} 1 ${point(OUTER, to)} L${point(INNER, to)} A${INNER} ${INNER} 0 ${large} 0 ${point(INNER, from)}Z`;
}

/** Centre of a tile's label, in percent of the wheel. */
export function tilePosition(index: number, count: number): { left: string; top: string } {
  const a = ((-90 + (index * 360) / count) * Math.PI) / 180;
  const radius = (OUTER + INNER) / 2 + 2;
  return {
    left: `${(((CENTER + radius * Math.cos(a)) / 400) * 100).toFixed(2)}%`,
    top: `${(((CENTER + radius * Math.sin(a)) / 400) * 100).toFixed(2)}%`,
  };
}

/** Which tile a pointer is aiming at, from its offset to the wheel's centre (in wheel radii). */
export function tileAt(dx: number, dy: number, count: number): number {
  const distance = Math.hypot(dx, dy);
  if (distance < INNER / CENTER || distance > 1.08) return -1;
  const degrees = ((Math.atan2(dy, dx) * 180) / Math.PI + 90 + 360) % 360;
  return Math.round(degrees / (360 / count)) % count;
}

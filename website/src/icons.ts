// Stroke icons on a 24x24 grid, drawn to sit beside SF Symbols the way the
// app uses them (sidebar rows, card headers). Rendered by Icon.astro.

function gear(): string {
  // Eight teeth around a ring, like gearshape.
  const teeth = 8;
  const outer = 9;
  const root = 7;
  const parts: string[] = [];
  for (let i = 0; i < teeth * 2; i++) {
    const step = (Math.PI * 2) / (teeth * 2);
    const radius = i % 2 === 0 ? outer : root;
    const a0 = i * step - step / 2 + (i % 2 === 0 ? step * 0.18 : -step * 0.18);
    const a1 = i * step + step / 2 - (i % 2 === 0 ? step * 0.18 : -step * 0.18);
    const p = (a: number) => `${(12 + radius * Math.cos(a)).toFixed(2)} ${(12 + radius * Math.sin(a)).toFixed(2)}`;
    parts.push(`${i === 0 ? "M" : "L"}${p(a0)}L${p(a1)}`);
  }
  return `${parts.join("")}ZM12 9a3 3 0 1 1 0 6 3 3 0 0 1 0-6z`;
}

export const icons = {
  // Sidebar sections (ContentView.sections)
  devices: "M12 3.5c3.4 0 5.75 2.5 5.75 6v5c0 3.5-2.35 6-5.75 6s-5.75-2.5-5.75-6v-5c0-3.5 2.35-6 5.75-6zM12 7v3.5",
  hud: "M12 3.5a8.5 8.5 0 1 1 0 17 8.5 8.5 0 0 1 0-17zM15.6 8.4l-2.2 5-5 2.2 2.2-5z",
  actions: "M12 3.5a8.5 8.5 0 1 1 0 17 8.5 8.5 0 0 1 0-17zM13.2 6.8 8.6 12.6h3.3l-1.1 4.6 4.6-5.8h-3.3z",
  voice: "M4 10.5v3M8 7.5v9M12 4.5v15M16 7.5v9M20 10.5v3",
  pointer: "M9.5 4.5v13.2l3.2-3.1 2.2 5 2.2-1-2.2-4.9 4.4-.2zM3 8h3.5M3.5 11.5h3M4 15h3",
  general: gear(),
  sync: "M5.2 11a7 7 0 0 1 12.3-3.8M18.8 13a7 7 0 0 1-12.3 3.8M17.8 3.8v3.7h-3.7M6.2 20.2v-3.7h3.7",
  // Cards and controls
  trackpad: "M4 5.5h16v13H4zM4 15h16M10.5 15v3.5M13.5 15v3.5",
  palette: "M12 3.5c4.7 0 8.5 3.4 8.5 7.6 0 2.4-1.9 4.1-4.2 4.1h-1.6c-1 0-1.7.8-1.7 1.7 0 .5.2.9.5 1.2.3.3.5.7.5 1.2 0 .9-.8 1.7-1.7 1.7H12c-4.7 0-8.5-3.8-8.5-8.5S7.3 3.5 12 3.5zM7.7 11.2h.1M10 7.7h.1M14.5 7.7h.1",
  rules: "M4 5h7v7H4zM13.5 6.5h6.5M13.5 10h4.5M4 15.5h16M4 19h11",
  keyboard: "M3 6.5h18v11H3zM6.5 10h1M10 10h1M13.5 10h1M17 10h.5M7 14h10",
  layers: "M12 3.5 3.5 8 12 12.5 20.5 8zM3.5 12.5 12 17l8.5-4.5M3.5 16.5 12 21l8.5-4.5",
  profiles: "M9 11a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7zM2.5 20c.6-3.6 3.2-5.5 6.5-5.5s5.9 1.9 6.5 5.5M16 4.3a3.5 3.5 0 0 1 0 6.4M17.8 14.8c2 .7 3.3 2.4 3.7 5.2",
  power: "M12 3.5v8M7 6.2a7.5 7.5 0 1 0 10 0",
  update: "M12 3.5a8.5 8.5 0 1 1 0 17 8.5 8.5 0 0 1 0-17zM12 7.5v8.5M8.5 12.5 12 16l3.5-3.5",
  terminal: "M3.5 5h17v14h-17zM7 9.5l3 2.5-3 2.5M12 15h5",
  sidebar: "M3.5 5h17v14h-17zM9.5 5v14M5.5 8.5h2M5.5 11h2M5.5 13.5h2",
  chevronDown: "M7 10l5 5 5-5",
  chevronUpDown: "M8 9.5l4-4 4 4M8 14.5l4 4 4-4",
  chevronRight: "M10 7l5 5-5 5",
  check: "M5 12.5l4.5 4.5L19 7.5",
  minus: "M6 12h12",
  plus: "M12 6v12M6 12h12",
  download: "M12 4v11M7.5 10.5 12 15l4.5-4.5M5 19.5h14",
  arrowUpRight: "M7 17 17 7M9 7h8v8",
  bolt: "M13 3 5.5 13.5h5.8L10.5 21 18.5 10.5h-5.8z",
  lock: "M6 11h12v9.5H6zM8.5 11V8a3.5 3.5 0 0 1 7 0v3",
  cloud: "M7 18.5a4.5 4.5 0 0 1-.5-9 6 6 0 0 1 11.4 1.6A3.8 3.8 0 0 1 17.5 18.5z",
  mac: "M3.5 4.5h17v11.5h-17zM9 20h6M12 16v4",
  doc: "M6 3.5h8l4 4v13H6zM14 3.5v4h4M9 12h6M9 15.5h6",
  mic: "M12 3.5a3 3 0 0 1 3 3v5a3 3 0 0 1-6 0v-5a3 3 0 0 1 3-3zM6 11a6 6 0 0 0 12 0M12 17v3.5",
} as const;

export type IconName = keyof typeof icons;

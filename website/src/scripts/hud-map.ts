// Moves the camera over the HUD map, with the app's numbers: a drag of 180
// points is one HUD, letting go past 45% commits, and an empty direction
// resists and springs back (AppExplorer.swift, orbitProgress).
import { project } from "./wheel-data";

const root = document.querySelector<HTMLElement>("[data-map]");
if (root) {
  const stage = root.firstElementChild as HTMLElement;
  const note = document.querySelector<HTMLElement>("[data-map-note]")!;
  const calm = matchMedia("(prefers-reduced-motion: reduce)");
  const huds = [...root.querySelectorAll<HTMLButtonElement>("[data-wheel]")].map((node) => ({
    node,
    x: Number(node.dataset.x),
    y: Number(node.dataset.y),
  }));
  type Hud = (typeof huds)[number];
  const find = (x: number, y: number) => huds.find((hud) => hud.x === x && hud.y === y);
  let current = find(0, 0)!;
  let camera = { x: 0, y: 0 };
  let frame = 0;

  function look(x: number, y: number) {
    camera = { x, y };
    for (const hud of huds) {
      const p = project(hud.x - x, hud.y - y);
      const { style } = hud.node;
      style.setProperty("--x", p.x.toFixed(1));
      style.setProperty("--y", p.y.toFixed(1));
      style.setProperty("--s", p.scale.toFixed(4));
      style.opacity = p.opacity.toFixed(3);
      style.zIndex = p.scale > 0.75 ? "2" : "1";
    }
  }

  function go(hud: Hud, focus = false) {
    if (hud !== current) {
      current = hud;
      for (const { node } of huds) {
        node.tabIndex = node === hud.node ? 0 : -1;
        node.toggleAttribute("aria-current", node === hud.node);
        if (node === hud.node) node.setAttribute("aria-current", "true");
      }
      const name = document.createElement("b");
      name.textContent = `${hud.node.dataset.name}.`;
      note.replaceChildren(name, ` ${hud.node.dataset.summary}`);
    }
    if (focus) hud.node.focus({ preventScroll: true });
    cancelAnimationFrame(frame);
    if (calm.matches) return look(hud.x, hud.y);
    const start = { ...camera };
    let began = 0;
    const step = (now: number) => {
      began ||= now;
      const t = Math.min(1, (now - began) / 320);
      const eased = 1 - (1 - t) ** 3;
      look(start.x + (hud.x - start.x) * eased, start.y + (hud.y - start.y) * eased);
      if (t < 1) frame = requestAnimationFrame(step);
    };
    frame = requestAnimationFrame(step);
  }

  /** One of eight directions, as a step on the map. */
  function heading(dx: number, dy: number) {
    const a = Math.round(Math.atan2(-dy, dx) / (Math.PI / 4)) * (Math.PI / 4);
    return { x: Math.round(Math.cos(a)), y: Math.round(Math.sin(a)) };
  }

  // Drag
  let drag: { id: number; x: number; y: number; step?: { x: number; y: number } } | undefined;
  let progress = 0;
  let suppress = false;
  root.addEventListener("pointerdown", (event) => {
    if (event.button) return;
    suppress = false;
    drag = { id: event.pointerId, x: event.clientX, y: event.clientY };
  });
  root.addEventListener("pointermove", (event) => {
    if (!drag || event.pointerId !== drag.id) return;
    const unit = stage.offsetWidth / 950; // screen pixels per app point
    const dx = (event.clientX - drag.x) / unit;
    const dy = (event.clientY - drag.y) / unit;
    if (!drag.step) {
      if (Math.hypot(dx, dy) < 14) return;
      // Dragging moves the map itself, so the camera goes the other way.
      drag.step = heading(-dx, -dy);
      root.setPointerCapture(drag.id);
      suppress = true;
      cancelAnimationFrame(frame);
    }
    const { step } = drag;
    const distance = Math.max(0, (-dx * step.x + dy * step.y) / Math.hypot(step.x, step.y));
    const open = find(current.x + step.x, current.y + step.y);
    progress = open ? Math.min(1, distance / 180) : 0.12 * (1 - Math.exp(-distance / 90));
    look(current.x + step.x * progress, current.y + step.y * progress);
  });
  const release = () => {
    const step = drag?.step;
    drag = undefined;
    if (!step) return;
    const next = find(current.x + step.x, current.y + step.y);
    go(next && progress >= 0.45 ? next : current);
    progress = 0;
  };
  root.addEventListener("pointerup", release);
  root.addEventListener("pointercancel", release);
  root.addEventListener("click", (event) => {
    if (suppress) return void (suppress = false);
    const node = (event.target as Element).closest("[data-wheel]");
    const hud = huds.find((h) => h.node === node);
    if (hud) go(hud);
  });

  // Two fingers sideways moves one HUD; up and down still scrolls the page.
  let quiet = 0;
  let sideways = 0;
  root.addEventListener(
    "wheel",
    (event) => {
      if (Math.abs(event.deltaX) <= Math.abs(event.deltaY)) return;
      event.preventDefault();
      clearTimeout(quiet);
      quiet = window.setTimeout(() => (sideways = 0), 140);
      if (!Number.isFinite(sideways)) return; // wait out the momentum
      sideways += event.deltaX;
      if (Math.abs(sideways) < 60) return;
      const next = find(current.x + Math.sign(sideways), current.y);
      if (next) go(next);
      sideways = Infinity;
    },
    { passive: false },
  );

  root.addEventListener("keydown", (event) => {
    const step = { ArrowRight: [1, 0], ArrowLeft: [-1, 0], ArrowUp: [0, 1], ArrowDown: [0, -1] }[event.key];
    if (!step || event.altKey || event.ctrlKey || event.metaKey) return;
    event.preventDefault();
    const next = find(current.x + step[0], current.y + step[1]);
    if (next) go(next, true);
  });
}

// The hero demo. It follows the app's one-finger picker
// (AppExplorerSelection.swift): touch the pad, move past a short threshold to
// light a tile, lift to choose it, tap without moving to go back. The pointer
// and the keyboard drive the same wheel.
import { hudMarkup, nearestAngle, slotAngle, slotTowards, space, tileCount, wheels, type HudState, type Tile, type WheelId } from "./wheel-data";
import type { Stage, View } from "./hero3d";

const demo = document.querySelector<HTMLElement>("[data-demo-hero]");
if (demo) {
  const $ = <T extends Element>(name: string) => demo.querySelector<T>(`[data-${name}]`)!;
  const scene = $<HTMLElement>("scene");
  const hud = $<HTMLElement>("hud");
  const face = $<SVGGElement>("face");
  const buttons = $<HTMLElement>("buttons");
  const center = $<HTMLButtonElement>("center");
  const pad = $<HTMLButtonElement>("pad");
  const finger = $<SVGCircleElement>("finger");
  const ring = $<SVGCircleElement>("ring");
  const trail = $<SVGLineElement>("trail");
  const note = $<HTMLElement>("note");
  const frontWindow = $<HTMLElement>("window");
  const windowTitle = $<HTMLElement>("window-title");
  const calm = matchMedia("(prefers-reduced-motion: reduce)");

  /** What the 3D stage draws from. Positions are in pad units, centre 0 0. */
  const view: View = { finger: { x: 0, y: 0 }, origin: { x: 0, y: 0 }, down: false, turn: 45, lit: true, open: true, taps: 0 };
  let stage: Stage | undefined;

  let wheel: WheelId = "main";
  let from: HudState["from"];
  let lit = 1;
  let reopen = 0;
  let touched = false; // the visitor has taken over from the intro

  const say = (strong: string, rest = "") => {
    const b = document.createElement("b");
    b.textContent = strong;
    note.replaceChildren(b, rest ? ` ${rest}` : "");
  };
  const invite = () => say("Drag on the trackpad.", "Let go to choose.");
  const redraw = () => stage?.wake();

  function aim(index: number) {
    if (index >= 0 && !wheels[wheel].tiles[index]) index = -1; // empty slot
    if (index === lit) return;
    const lens = face.querySelector<SVGGElement>(".lens")!;
    if (index >= 0) {
      const target = nearestAngle(view.turn, slotAngle(index, tileCount(wheel)) + 90);
      // Appear in place; glide only from tile to tile.
      lens.classList.toggle("snap", lit < 0);
      lens.style.setProperty("--turn", `${target}deg`);
      if (lit < 0) lens.getBoundingClientRect();
      lens.classList.remove("snap");
      view.turn = target;
    }
    lens.classList.toggle("on", index >= 0);
    lit = index;
    view.lit = index >= 0;
    redraw();
  }

  function draw(next: WheelId, parent?: HudState["from"]) {
    const refocus = hud.contains(document.activeElement);
    wheel = next;
    from = parent;
    lit = -1;
    view.lit = false;
    face.innerHTML = hudMarkup({ wheel, from, hits: true });
    const count = tileCount(wheel);
    buttons.replaceChildren(
      ...wheels[wheel].tiles.flatMap((tile, i) => {
        if (!tile) return [];
        const button = document.createElement("button");
        const angle = (slotAngle(i, count) * Math.PI) / 180;
        button.type = "button";
        button.dataset.i = String(i);
        button.tabIndex = i ? -1 : 0;
        button.style.left = `${50 + 38.16 * Math.cos(angle)}%`;
        button.style.top = `${50 + 38.16 * Math.sin(angle)}%`;
        button.textContent = tile.label + (tile.opens ? ", opens a wheel" : tile.active ? ", active app" : "");
        return [button];
      }),
    );
    center.textContent = wheel === "main" ? "Start voice mode" : wheel === "media" ? "Play / pause" : "Back to the main wheel";
    if (refocus) buttons.querySelector<HTMLElement>("button")?.focus();
    redraw();
  }

  /** The app's entrance: 0.985 to 1 and 85% to 100% in 160 ms. */
  function enter() {
    hud.classList.remove("closed", "enter");
    void hud.offsetWidth;
    hud.classList.add("enter");
    hud.inert = false;
    view.open = true;
    redraw();
  }

  function open() {
    clearTimeout(reopen);
    if (view.open) return;
    draw("main");
    enter();
    invite();
  }

  function close() {
    const refocus = hud.contains(document.activeElement);
    aim(-1);
    hud.classList.add("closed");
    hud.inert = true;
    view.open = false;
    if (refocus) pad.focus({ preventScroll: true });
    redraw();
  }

  function run(tile: Tile) {
    close();
    const { icon } = tile;
    if ("frame" in icon) {
      const [left, top, width, height] = icon.frame;
      Object.assign(frontWindow.style, { left: `${left}%`, top: `${top}%`, width: `${width}%`, height: `${height}%` });
    } else if ("app" in icon) windowTitle.textContent = tile.label;
    say(tile.result ?? tile.label, "Tap the trackpad for the wheel.");
    // Keyboard focus is on the pad now, so only reopen for pointer users.
    if (document.activeElement !== pad || !pad.matches(":focus-visible")) reopen = window.setTimeout(open, 2600);
  }

  function choose(index: number) {
    const tile = wheels[wheel].tiles[index];
    if (!tile || !view.open) return;
    aim(index);
    if (tile.opens) {
      const parent = { index, count: tileCount(wheel) };
      draw(tile.opens, parent);
      enter();
      say(`${wheels[wheel].name}.`, "Tap the center or press Escape to go back.");
    } else run(tile);
  }

  function back() {
    if (wheel === "main") return close();
    draw("main");
    enter();
    invite();
  }

  function tapCenter() {
    if (wheel === "media") run(wheels.media.tiles[1]!);
    else if (wheel === "main") say("Voice mode starts here.", "Say a command and Rota shows the best matches. It is the one paid extra.");
    else back();
  }

  // Trackpad. offsetX and offsetY are in the pad's own plane, so a swipe that
  // looks foreshortened on screen still has its real direction.
  const place = (node: SVGElement, p: { x: number; y: number }, x = "cx", y = "cy") => {
    node.setAttribute(x, String(p.x + space.pad.width / 2));
    node.setAttribute(y, String(p.y + space.pad.height / 2));
  };
  function touch(x: number, y: number) {
    view.origin = view.finger = { x, y };
    view.down = true;
    view.taps++;
    [finger, ring].forEach((node) => place(node, view.origin));
    place(trail, view.origin, "x1", "y1");
    place(trail, view.origin, "x2", "y2");
    pad.classList.remove("down");
    void pad.offsetWidth;
    pad.classList.add("down");
    redraw();
  }
  function drag(x: number, y: number) {
    view.finger = { x, y };
    place(finger, view.finger);
    place(trail, view.finger, "x2", "y2");
    const dx = x - view.origin.x;
    const dy = y - view.origin.y;
    if (view.open) aim(Math.hypot(dx, dy) < 4 ? -1 : slotTowards(dx, dy, tileCount(wheel)));
    redraw();
  }
  function lift() {
    view.down = false;
    pad.classList.remove("down");
    redraw();
  }
  const local = (event: PointerEvent) => ({
    x: (event.offsetX / pad.offsetWidth - 0.5) * space.pad.width,
    y: (event.offsetY / pad.offsetHeight - 0.5) * space.pad.height,
  });
  let travel = 0;
  let opening = false;
  let dragged = false; // a real pointer is down, not the intro's
  pad.addEventListener("pointerdown", (event) => {
    if (event.button) return;
    takeOver();
    pad.setPointerCapture(event.pointerId);
    const p = local(event);
    travel = 0;
    dragged = true;
    opening = !view.open;
    aim(-1);
    touch(p.x, p.y);
    open();
  });
  pad.addEventListener("pointermove", (event) => {
    if (!dragged) return;
    const p = local(event);
    travel = Math.max(travel, Math.hypot(p.x - view.origin.x, p.y - view.origin.y));
    drag(p.x, p.y);
  });
  pad.addEventListener("pointerup", () => {
    if (!dragged) return;
    dragged = false;
    lift();
    if (lit >= 0) choose(lit);
    else if (travel < 2 && !opening && wheel !== "main") back();
  });
  pad.addEventListener("pointercancel", () => {
    dragged = false;
    lift();
    aim(-1);
  });
  pad.addEventListener("click", (event) => {
    // Pointers are handled above; this is Return, Space or assistive tech.
    if (event.detail) return;
    takeOver();
    if (view.open) close();
    else {
      open();
      buttons.querySelector<HTMLElement>("button")?.focus({ preventScroll: true });
    }
  });

  // The wheel itself
  const indexOf = (target: EventTarget | null) => {
    const node = (target as Element | null)?.closest<SVGElement | HTMLElement>("[data-i]");
    return node ? Number(node.dataset.i) : -1;
  };
  hud.addEventListener("pointermove", (event) => {
    if (event.pointerType === "touch") return;
    takeOver();
    aim(indexOf(event.target));
  });
  hud.addEventListener("pointerleave", () => touched && aim(-1));
  hud.addEventListener("click", (event) => {
    takeOver();
    const target = event.target as Element;
    if (target.closest("[data-hub], [data-center]")) return tapCenter();
    const index = indexOf(target);
    if (index >= 0) choose(index);
  });
  hud.addEventListener("focusin", (event) => {
    const index = indexOf(event.target);
    if (index < 0) return;
    takeOver();
    aim(index);
  });
  hud.addEventListener("focusout", (event) => {
    if (indexOf(event.target) >= 0 && !hud.contains(event.relatedTarget as Node)) aim(-1);
  });
  demo.addEventListener("keydown", (event) => {
    if (event.altKey || event.ctrlKey || event.metaKey) return;
    if (event.key === "Escape" && view.open) {
      event.preventDefault();
      return back();
    }
    const step = { ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1 }[event.key];
    if (!step || !hud.contains(event.target as Node)) return;
    event.preventDefault();
    const all = [...buttons.querySelectorAll<HTMLElement>("button")];
    const next = all[(all.indexOf(document.activeElement as HTMLElement) + step + all.length) % all.length];
    all.forEach((button) => (button.tabIndex = button === next ? 0 : -1));
    next.focus();
  });

  // One short run of the gesture, once, until somebody takes over.
  let intro = 0;
  function takeOver() {
    if (touched) return;
    touched = true;
    cancelAnimationFrame(intro);
    if (view.down) lift();
  }
  function play() {
    if (touched || calm.matches || intro) return;
    // Seconds, then where the finger is: rest, up right, right, and home.
    const keys = [
      [0, 0, 2],
      [0.35, 0, 2],
      [0.75, 9, -7],
      [1.25, 9, -7],
      [1.7, 13, 2],
      [2.2, 13, 2],
      [2.6, 9, -7],
      [3.2, 9, -7],
    ];
    aim(-1);
    touch(0, 2);
    let start = 0;
    const step = (now: number) => {
      start ||= now;
      const t = (now - start) / 1000;
      const i = keys.findIndex(([time]) => time > t);
      if (i < 0) return lift();
      const [t0, x0, y0] = keys[i - 1];
      const [t1, x1, y1] = keys[i];
      const u = (t - t0) / (t1 - t0);
      const eased = u * u * (3 - 2 * u);
      drag(x0 + (x1 - x0) * eased, y0 + (y1 - y0) * eased);
      intro = requestAnimationFrame(step);
    };
    intro = requestAnimationFrame(step);
  }

  /** 3D is for large, capable screens. Everyone else keeps the still image. */
  function wants3D(): boolean {
    const connection = (navigator as { connection?: { saveData?: boolean; effectiveType?: string } }).connection;
    if (calm.matches || !matchMedia("(min-width: 720px)").matches) return false;
    if (connection?.saveData || /2g|3g/.test(connection?.effectiveType ?? "")) return false;
    return "WebGL2RenderingContext" in window;
  }
  async function start() {
    if (wants3D()) {
      try {
        const { mount } = await import("./hero3d");
        stage = mount(scene, view);
      } catch {
        // No WebGL, or the script did not arrive: the still image stays.
      }
    }
    play();
  }
  const idle = window.requestIdleCallback ?? ((run: () => void) => setTimeout(run, 200));
  const seen = new IntersectionObserver(
    ([entry]) => {
      if (!entry.isIntersecting) return;
      seen.disconnect();
      idle(() => void start(), { timeout: 2000 });
    },
    { threshold: 0.35 },
  );
  const watch = () => seen.observe(scene);
  if (document.readyState === "complete") watch();
  else addEventListener("load", watch, { once: true });
}

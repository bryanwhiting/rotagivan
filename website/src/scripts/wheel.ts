// The home page wheel. Aiming (pointer direction or keyboard focus) moves the
// glass lens; a click or keys 1 to 8 choose; group tiles open a nested wheel;
// Escape goes back, clears, then closes. Window tiles tile the desk's front window.
import {
  closed,
  crumbPath,
  hubIcons,
  iconMarkup,
  intro,
  lensPath,
  nearestAngle,
  root,
  tileAt,
  tilePath,
  tilePosition,
  type Tile,
} from "./wheel-data";

const hud = document.querySelector<HTMLElement>("[data-hud]");
if (hud) {
  const $ = <T extends Element>(selector: string) => hud.querySelector<T>(selector)!;
  const desk = $<HTMLElement>("[data-desk]");
  const wheel = $<HTMLElement>("[data-wheel]");
  const sectors = $<SVGGElement>("[data-sectors]");
  const crumbs = $<SVGGElement>("[data-crumbs]");
  const tiles = $<HTMLElement>("[data-tiles]");
  const lens = $<HTMLElement>("[data-lens]");
  const lensShapes = [...hud.querySelectorAll<SVGPathElement>("[data-lens-shape]")];
  const hub = $<HTMLButtonElement>("[data-hub]");
  const hubIcon = $<SVGPathElement>("[data-hub-icon]");
  const level = $<HTMLElement>("[data-level]");
  const reopen = $<HTMLButtonElement>("[data-reopen]");
  const cursor = $<SVGElement>("[data-cursor]");
  const ripple = $<HTMLElement>("[data-ripple]");
  const frontWindow = $<HTMLElement>("[data-front-window]");
  const title = $<HTMLElement>("[data-title]");
  const paid = $<HTMLElement>("[data-paid]");
  const body = $<HTMLElement>("[data-body]");
  const result = $<HTMLElement>("[data-result]");

  let items = root;
  let group: Tile | undefined; // the open nested wheel, if any
  let groupIndex = -1;
  let aimed = -1; // pointer direction
  let focused = -1; // keyboard focus
  let chosen = -1; // last chosen leaf
  let turn = 0; // lens rotation in degrees, unwrapped so it always takes the short way
  let lensOn = false;
  let isOpen = true;

  const paths = () => [...sectors.querySelectorAll<SVGPathElement>("path")];
  const buttons = () => [...tiles.querySelectorAll<HTMLButtonElement>("button")];

  function describe(tile: { title?: string; body?: string; paid?: boolean } | undefined, outcome = "") {
    title.textContent = tile?.title ?? intro.title;
    body.textContent = tile?.body ?? intro.body;
    paid.hidden = !tile?.paid;
    result.textContent = outcome;
  }

  /** Place the lens on the aimed tile, else the focused one, else the chosen one. */
  function updateLens() {
    const target = aimed >= 0 ? aimed : focused >= 0 ? focused : chosen;
    paths().forEach((p, i) => p.classList.toggle("lit", i === target));
    if (target < 0) {
      lens.classList.remove("on");
      lensOn = false;
      return;
    }
    const next = nearestAngle(turn, (target * 360) / items.length);
    if (!lensOn) {
      // Appear in place instead of gliding in from wherever it last was.
      lens.classList.add("snap");
      lens.style.setProperty("--turn", `${next}deg`);
      void lens.offsetWidth;
      lens.classList.remove("snap");
    } else {
      lens.style.setProperty("--turn", `${next}deg`);
    }
    turn = next;
    lens.classList.add("on");
    lensOn = true;
  }

  function setFocusRing(index: number, on: boolean) {
    paths()[index]?.classList.toggle("focus", on);
  }

  function press(index: number) {
    chosen = index;
    buttons().forEach((b, i) => b.setAttribute("aria-pressed", String(i === index)));
    updateLens();
  }

  function replay(element: HTMLElement, className: string) {
    element.classList.remove(className);
    void element.offsetWidth;
    element.classList.add(className);
  }

  function draw(next: Tile[]) {
    const hadFocus = wheel.contains(document.activeElement);
    const depth = group ? 1 : 0;
    items = next;
    aimed = focused = chosen = -1;
    sectors.innerHTML = items.map((_, i) => `<path d="${tilePath(i, items.length, depth)}" data-i="${i}"/>`).join("");
    crumbs.innerHTML = group
      ? root.map((_, i) => `<path d="${crumbPath(i, root.length, 0)}"${i === groupIndex ? ' class="on"' : ""}/>`).join("")
      : "";
    lensShapes.forEach((shape) => shape.setAttribute("d", lensPath(items.length, depth)));
    lens.classList.remove("on");
    lensOn = false;
    turn = 0;
    tiles.replaceChildren(
      ...items.map((tile, i) => {
        const button = document.createElement("button");
        button.type = "button";
        button.className = "hud-tile";
        button.dataset.i = String(i);
        button.setAttribute("aria-pressed", "false");
        Object.assign(button.style, tilePosition(i, items.length));
        button.innerHTML = `<svg viewBox="0 0 24 24" aria-hidden="true">${iconMarkup(tile)}</svg>`;
        const label = document.createElement("span");
        label.textContent = tile.label;
        button.append(label);
        if (tile.children) {
          const hint = document.createElement("span");
          hint.className = "visually-hidden";
          hint.textContent = ", opens a wheel";
          const more = document.createElement("i");
          more.className = "hud-more";
          more.setAttribute("aria-hidden", "true");
          more.style.setProperty("--a", `${(i * 360) / items.length}deg`);
          button.append(hint, more);
        }
        return button;
      }),
    );
    hubIcon.setAttribute("d", group ? hubIcons.back : hubIcons.close);
    level.textContent = group ? "02" : "01";
    hub.setAttribute("aria-label", group ? `Back to the main wheel from ${group.label}` : "Close the wheel");
    wheel.classList.toggle("nested", Boolean(group));
    replay(wheel, "opening");
    if (hadFocus) hub.focus();
  }

  function tileWindow(frame: [number, number, number, number]) {
    const [left, top, width, height] = frame;
    frontWindow.classList.add("tiled");
    Object.assign(frontWindow.style, { left: `${left}%`, top: `${top}%`, width: `${width}%`, height: `${height}%` });
  }

  function choose(index: number) {
    const tile = items[index];
    if (!tile || !isOpen) return;
    hideCursor();
    if (tile.children) {
      group = tile;
      groupIndex = index;
      draw(tile.children);
      describe(tile);
      return;
    }
    press(index);
    describe(group ?? tile, tile.result);
    if (tile.frame) tileWindow(tile.frame);
  }

  function close() {
    const hadFocus = wheel.contains(document.activeElement);
    isOpen = false;
    aimed = focused = -1;
    press(-1);
    wheel.inert = true;
    wheel.classList.remove("opening", "arriving");
    wheel.classList.add("closed");
    reopen.hidden = false;
    desk.classList.add("is-closed");
    title.textContent = closed.title;
    body.textContent = closed.body;
    paid.hidden = true;
    result.textContent = "";
    if (hadFocus) reopen.focus();
  }

  function open() {
    if (isOpen) return;
    const hadFocus = document.activeElement === reopen;
    isOpen = true;
    wheel.inert = false;
    wheel.classList.remove("closed");
    replay(ripple, "tap");
    wheel.classList.add("again");
    replay(wheel, "arriving");
    reopen.hidden = true;
    desk.classList.remove("is-closed");
    describe(undefined);
    if (hadFocus) hub.focus();
  }

  function back() {
    if (group) {
      group = undefined;
      groupIndex = -1;
      draw(root);
      describe(undefined);
    } else if (chosen >= 0) {
      press(-1);
      describe(undefined);
    } else {
      close();
    }
  }

  let cursorShown = true;
  function hideCursor() {
    if (!cursorShown) return;
    cursorShown = false;
    cursor.classList.add("gone");
  }

  const indexAt = (event: { clientX: number; clientY: number }) => {
    const box = wheel.getBoundingClientRect();
    const radius = box.width / 2;
    return tileAt((event.clientX - box.left - radius) / radius, (event.clientY - box.top - radius) / radius, items.length);
  };

  wheel.addEventListener("pointermove", (event) => {
    if (event.pointerType === "touch") return;
    hideCursor();
    const index = indexAt(event);
    if (index === aimed) return;
    aimed = index;
    updateLens();
  });
  wheel.addEventListener("pointerleave", () => {
    if (aimed === -1) return;
    aimed = -1;
    updateLens();
  });
  wheel.addEventListener("click", (event) => {
    const target = event.target as Element;
    if (target.closest("[data-hub]")) return back();
    const hit = target.closest<HTMLElement>("button[data-i]");
    const index = hit ? Number(hit.dataset.i) : indexAt(event);
    if (index >= 0) choose(index);
  });
  wheel.addEventListener("focusin", (event) => {
    const button = (event.target as Element).closest<HTMLElement>("button[data-i]");
    if (!button) return;
    const index = Number(button.dataset.i);
    focused = index;
    setFocusRing(index, button.matches(":focus-visible"));
    updateLens();
  });
  wheel.addEventListener("focusout", (event) => {
    const button = (event.target as Element).closest<HTMLElement>("button[data-i]");
    if (!button) return;
    setFocusRing(Number(button.dataset.i), false);
    focused = -1;
    updateLens();
  });
  reopen.addEventListener("click", open);
  // While closed, a click anywhere on the desk opens the wheel again, like the next tap.
  desk.addEventListener("click", (event) => {
    if (!isOpen && !(event.target as Element).closest("[data-reopen], [data-wheel]")) open();
  });

  // Number keys work while the pointer is over the wheel or focus is inside
  // it, so they never hijack typing elsewhere on the page.
  let over = false;
  hud.addEventListener("pointerenter", (event) => {
    over = true;
    if (event.pointerType !== "touch") hideCursor();
  });
  hud.addEventListener("pointerleave", () => (over = false));
  document.addEventListener("keydown", (event) => {
    if (event.altKey || event.ctrlKey || event.metaKey) return;
    if (!over && !hud.contains(document.activeElement)) return;
    if (!isOpen) return;
    if (event.key === "Escape") {
      event.preventDefault();
      back();
    } else if (/^[1-9]$/.test(event.key) && Number(event.key) <= items.length) {
      event.preventDefault();
      choose(Number(event.key) - 1);
    }
  });
}

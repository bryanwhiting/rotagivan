import { intro, root, sectorPath, tileAt, tilePosition, type Tile } from "./wheel-data";

const hud = document.querySelector<HTMLElement>("[data-hud]");
if (hud) {
  const wheel = hud.querySelector<HTMLElement>("[data-wheel]")!;
  const sectors = hud.querySelector<SVGGElement>("[data-sectors]")!;
  const tiles = hud.querySelector<HTMLElement>("[data-tiles]")!;
  const hub = hud.querySelector<HTMLButtonElement>("[data-hub]")!;
  const hubLabel = hud.querySelector<HTMLElement>("[data-hub-label]")!;
  const title = hud.querySelector<HTMLElement>("[data-title]")!;
  const paid = hud.querySelector<HTMLElement>("[data-paid]")!;
  const body = hud.querySelector<HTMLElement>("[data-body]")!;
  const result = hud.querySelector<HTMLElement>("[data-result]")!;
  const screen = hud.querySelector<HTMLElement>("[data-screen]")!;
  const frame = hud.querySelector<HTMLElement>("[data-frame]")!;

  let group: Tile | undefined; // the open nested wheel, if any
  let items = root;
  let aimed = -1;

  const paths = () => [...sectors.querySelectorAll<SVGPathElement>("path")];
  const buttons = () => [...tiles.querySelectorAll<HTMLButtonElement>("button")];

  function describe(tile: { title?: string; body?: string; paid?: boolean } | undefined, outcome = "") {
    title.textContent = tile?.title ?? intro.title;
    body.textContent = tile?.body ?? intro.body;
    paid.hidden = !tile?.paid;
    result.textContent = outcome;
  }

  function aim(index: number) {
    if (index === aimed) return;
    aimed = index;
    paths().forEach((p, i) => p.classList.toggle("aimed", i === index));
  }

  function press(index: number) {
    paths().forEach((p, i) => p.classList.toggle("chosen", i === index));
    buttons().forEach((b, i) => b.setAttribute("aria-pressed", String(i === index)));
  }

  function draw(next: Tile[]) {
    const hadFocus = wheel.contains(document.activeElement);
    items = next;
    aimed = -1;
    sectors.innerHTML = items.map((_, i) => `<path d="${sectorPath(i, items.length)}" data-i="${i}"/>`).join("");
    tiles.replaceChildren(
      ...items.map((tile, i) => {
        const button = document.createElement("button");
        button.type = "button";
        button.className = "hud-tile";
        button.dataset.i = String(i);
        button.setAttribute("aria-pressed", "false");
        Object.assign(button.style, tilePosition(i, items.length));
        if (tile.icon) button.innerHTML = `<svg viewBox="0 0 24 24" aria-hidden="true"><path d="${tile.icon}"/></svg>`;
        const label = document.createElement("span");
        label.textContent = tile.label;
        button.append(label);
        return button;
      }),
    );
    hubLabel.textContent = group ? "Back" : "Rota";
    hub.setAttribute("aria-label", group ? `Back to the main wheel from ${group.label}` : "Rota: reset the demo");
    wheel.classList.toggle("nested", Boolean(group));
    screen.hidden = !items.some((tile) => tile.frame);
    Object.assign(frame.style, { left: "18%", top: "16%", width: "56%", height: "62%" });
    // Replay the short open animation, and keep keyboard users inside the wheel.
    wheel.classList.remove("opening");
    void wheel.offsetWidth;
    wheel.classList.add("opening");
    if (hadFocus) hub.focus();
  }

  function choose(index: number) {
    const tile = items[index];
    if (!tile) return;
    if (tile.children) {
      group = tile;
      draw(tile.children);
      describe(tile);
      return;
    }
    press(index);
    describe(group ?? tile, tile.result);
    if (tile.frame) {
      const [left, top, width, height] = tile.frame;
      Object.assign(frame.style, { left: `${left}%`, top: `${top}%`, width: `${width}%`, height: `${height}%` });
    }
  }

  function back() {
    if (!group) {
      press(-1);
      describe(undefined);
      return;
    }
    group = undefined;
    draw(root);
    describe(undefined);
  }

  wheel.addEventListener("pointermove", (event) => {
    if (event.pointerType === "touch") return;
    const box = wheel.getBoundingClientRect();
    const radius = box.width / 2;
    aim(tileAt((event.clientX - box.left - radius) / radius, (event.clientY - box.top - radius) / radius, items.length));
  });
  wheel.addEventListener("pointerleave", () => aim(-1));
  wheel.addEventListener("click", (event) => {
    const target = event.target as Element;
    if (target.closest("[data-hub]")) return back();
    const hit = target.closest<HTMLElement | SVGElement>("[data-i]");
    const index = hit ? Number(hit.dataset.i) : aimed;
    if (index >= 0) choose(index);
  });
  // Number keys work while the pointer is over the wheel or focus is inside it,
  // so they never hijack typing elsewhere on the page.
  let over = false;
  hud.addEventListener("pointerenter", () => (over = true));
  hud.addEventListener("pointerleave", () => (over = false));
  document.addEventListener("keydown", (event) => {
    if (event.altKey || event.ctrlKey || event.metaKey) return;
    if (!over && !hud.contains(document.activeElement)) return;
    if (event.key === "Escape") {
      event.preventDefault();
      back();
    } else if (/^[1-9]$/.test(event.key) && Number(event.key) <= items.length) {
      event.preventDefault();
      choose(Number(event.key) - 1);
    }
  });
}

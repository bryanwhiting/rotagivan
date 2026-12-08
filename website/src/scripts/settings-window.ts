// The settings-window replica on the home page: sidebar tabs (arrow keys
// move between sections), a sidebar toggle, switches, segmented controls with
// a sliding thumb, and steppers. The tile stepper redraws the HUD preview.
import { lensPath, tilePath } from "./wheel-data";

const root = document.querySelector<HTMLElement>("[data-settings]");
if (root) {
  const tabs = [...root.querySelectorAll<HTMLButtonElement>('[role="tab"]')];
  const title = root.querySelector<HTMLElement>("[data-sw-title]")!;

  function select(tab: HTMLButtonElement, focus = false) {
    for (const other of tabs) {
      const selected = other === tab;
      other.setAttribute("aria-selected", String(selected));
      other.tabIndex = selected ? 0 : -1;
      const pane = root!.querySelector<HTMLElement>(`#${other.getAttribute("aria-controls")}`);
      if (pane) pane.hidden = !selected;
    }
    title.textContent = tab.dataset.title ?? "";
    if (focus) tab.focus();
    // Thumbs in a pane that was hidden could not be measured until now.
    root!.querySelectorAll<HTMLElement>("[data-seg]").forEach(placeThumb);
  }

  tabs.forEach((tab, index) => {
    tab.addEventListener("click", () => select(tab));
    tab.addEventListener("keydown", (event) => {
      const keys: Record<string, number> = {
        ArrowDown: index + 1,
        ArrowRight: index + 1,
        ArrowUp: index - 1,
        ArrowLeft: index - 1,
        Home: 0,
        End: tabs.length - 1,
      };
      if (!(event.key in keys)) return;
      event.preventDefault();
      select(tabs[(keys[event.key] + tabs.length) % tabs.length], true);
    });
  });

  const toggle = root.querySelector<HTMLButtonElement>("[data-sidebar-toggle]");
  toggle?.addEventListener("click", () => {
    const collapsed = root.classList.toggle("rail");
    toggle.setAttribute("aria-expanded", String(!collapsed));
    toggle.setAttribute("aria-label", collapsed ? "Show sidebar" : "Hide sidebar");
  });

  root.querySelectorAll<HTMLButtonElement>('[role="switch"]').forEach((control) => {
    control.addEventListener("click", () => {
      control.setAttribute("aria-checked", String(control.getAttribute("aria-checked") !== "true"));
    });
  });

  // Segmented controls: one thumb slides under the selected segment.
  function placeThumb(group: HTMLElement) {
    const selected = group.querySelector<HTMLElement>('[aria-checked="true"]');
    let thumb = group.querySelector<HTMLElement>(".seg-thumb");
    if (!selected || !group.offsetWidth) return;
    if (!thumb) {
      thumb = document.createElement("span");
      thumb.className = "seg-thumb";
      thumb.setAttribute("aria-hidden", "true");
      group.prepend(thumb);
      group.classList.add("ready");
      thumb.style.transition = "none";
      requestAnimationFrame(() => thumb && (thumb.style.transition = ""));
    }
    thumb.style.width = `${selected.offsetWidth}px`;
    thumb.style.transform = `translateX(${selected.offsetLeft - 2}px)`;
  }
  root.querySelectorAll<HTMLElement>("[data-seg]").forEach((group) => {
    const options = [...group.querySelectorAll<HTMLButtonElement>('[role="radio"]')];
    const choose = (option: HTMLButtonElement, focus = false) => {
      options.forEach((o) => {
        o.setAttribute("aria-checked", String(o === option));
        o.tabIndex = o === option ? 0 : -1;
      });
      if (focus) option.focus();
      placeThumb(group);
    };
    options.forEach((option, index) => {
      option.tabIndex = option.getAttribute("aria-checked") === "true" ? 0 : -1;
      option.addEventListener("click", () => choose(option));
      option.addEventListener("keydown", (event) => {
        const step = event.key === "ArrowRight" || event.key === "ArrowDown" ? 1 : event.key === "ArrowLeft" || event.key === "ArrowUp" ? -1 : 0;
        if (!step) return;
        event.preventDefault();
        choose(options[(index + step + options.length) % options.length], true);
      });
    });
    placeThumb(group);
  });
  window.addEventListener("resize", () => root.querySelectorAll<HTMLElement>("[data-seg]").forEach(placeThumb));

  // Steppers, and the HUD preview that follows "Tiles".
  const preview = root.querySelector<SVGSVGElement>("[data-mini-wheel]");
  const previewLabel = root.querySelector<HTMLElement>("[data-preview-label]");
  let tileCount = 8;
  function updatePreview() {
    if (!preview) return;
    const sectors = preview.querySelector<SVGGElement>("[data-mini-sectors]")!;
    sectors.innerHTML = Array.from({ length: tileCount }, (_, i) => `<path d="${tilePath(i, tileCount)}"/>`).join("");
    const lens = preview.querySelector<SVGGElement>("[data-mini-lens]")!;
    lens.querySelectorAll("path").forEach((p) => p.setAttribute("d", lensPath(tileCount)));
    lens.setAttribute("transform", `rotate(${360 / tileCount} 152 152)`);
    if (previewLabel) previewLabel.textContent = `${tileCount} tiles`;
  }
  root.querySelectorAll<HTMLElement>("[data-stepper]").forEach((stepper) => {
    const output = stepper.querySelector("output")!;
    const min = Number(stepper.dataset.min);
    const max = Number(stepper.dataset.max);
    const step = Number(stepper.dataset.step);
    const unit = stepper.dataset.unit ?? "";
    let value = parseFloat(output.textContent ?? "0");
    const buttons = [...stepper.querySelectorAll<HTMLButtonElement>("[data-delta]")];
    const render = () => {
      output.textContent = `${value}${unit}`;
      buttons.forEach((b) => (b.disabled = Number(b.dataset.delta) < 0 ? value <= min : value >= max));
      if (stepper.hasAttribute("data-preview")) {
        tileCount = value;
        updatePreview();
      }
    };
    buttons.forEach((button) =>
      button.addEventListener("click", () => {
        value = Math.min(max, Math.max(min, value + Number(button.dataset.delta) * step));
        render();
      }),
    );
    render();
  });
}

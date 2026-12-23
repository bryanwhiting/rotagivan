// The live half of the hero: the trackpad, the light a finger leaves on it and
// the edge of the HUD's glass, drawn with three.js. The HUD's face stays DOM.
// Geometry is procedural and every material is a small shader, so there are no
// models, textures or lights to download. It draws on demand: the loop ends as
// soon as nothing is moving, and never starts while the hero is off screen.
import {
  BufferAttribute,
  BufferGeometry,
  Color,
  CylinderGeometry,
  DoubleSide,
  ExtrudeGeometry,
  Group,
  LinearSRGBColorSpace,
  Mesh,
  PerspectiveCamera,
  PlaneGeometry,
  Scene,
  ShaderMaterial,
  Shape,
  Vector2,
  Vector3,
  WebGLRenderer,
  type IUniform,
} from "three";
import { space } from "./wheel-data";

export type View = {
  finger: { x: number; y: number };
  origin: { x: number; y: number };
  down: boolean;
  /** Lens angle in degrees, clockwise from twelve o'clock, unwrapped. */
  turn: number;
  lit: boolean;
  open: boolean;
  taps: number;
};
export type Stage = { wake(): void };

const { hud, pad, bleed, height, perspective } = space;
const rad = Math.PI / 180;
const THICK = 1.7;

const uniforms = {
  dark: { value: 0 },
  finger: { value: new Vector2() },
  origin: { value: new Vector2() },
  down: { value: 0 },
  turn: { value: 0 },
  lit: { value: 0 },
  open: { value: 1 },
  ripple: { value: 1 },
  tilt: { value: new Vector2() },
};

/** Uniforms shared by every material, plus helpers for rounded boxes and sectors. */
const head = /* glsl */ `
precision highp float;
uniform float dark, down, turn, lit, open, ripple;
uniform vec2 finger, origin, tilt;
const vec3 BLUE = vec3(.58, .8, 1.);
float box(vec2 p, vec2 b, float r) { vec2 q = abs(p) - b + r; return length(max(q, 0.)) + min(max(q.x, q.y), 0.) - r; }
// 1 at the lit direction, 0 half a tile away. Angles run clockwise from up.
float towards(vec2 d, float spread) {
  float a = atan(d.x, d.y) - turn;
  a = abs(mod(a + 3.14159, 6.28318) - 3.14159);
  return 1. - smoothstep(spread * .7, spread * 1.3, a);
}
// Breaks up banding in the wide, dark gradients.
float grain(vec2 p) { return (fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453) - .5) / 255.; }
`;

const varyings = /* glsl */ `
varying vec3 vPos, vNormal, vView;
void main() {
  vec4 eye = modelViewMatrix * vec4(position, 1.);
  vPos = position; vNormal = normalize(normalMatrix * normal); vView = normalize(-eye.xyz);
  gl_Position = projectionMatrix * eye;
}`;

function material(fragment: string, options: { vertex?: string; side?: typeof DoubleSide } = {}) {
  return new ShaderMaterial({
    uniforms: uniforms as Record<string, IUniform>,
    vertexShader: options.vertex ? head + options.vertex : varyings,
    fragmentShader: `${head}varying vec3 vPos, vNormal, vView;\n${fragment}`,
    transparent: true,
    depthWrite: false,
    ...(options.side === undefined ? {} : { side: options.side }),
  });
}

const vec2 = (x: number, y: number) => `vec2(${x.toFixed(3)}, ${y.toFixed(3)})`;
const PAD = `${vec2(pad.width / 2, pad.height / 2)}, ${pad.radius.toFixed(2)}`;

/** Contact shadow under the pad, and the pool of light a touch throws past it. */
const floor = material(/* glsl */ `
void main() {
  float d = box(vPos.xy, ${PAD});
  float shade = exp(-max(d, 0.) * .19) * mix(.32, .8, dark) * smoothstep(17., 0., d);
  float under = exp(-length((vPos.xy - finger) * vec2(.7, 1.)) * .07) * down;
  float halo = exp(-max(d, 0.) * .22) * smoothstep(17., 0., d) * (.1 + .5 * under) * dark;
  vec3 color = mix(vec3(.10, .16, .23), vec3(0.), dark);
  float a = shade * (1. - halo);
  gl_FragColor = vec4(mix(color, BLUE, halo / max(.001, a + halo)), clamp(a + halo * .8, 0., 1.));
}`);

/** The aluminium body: top to bottom shading, with a bright machined edge. */
const body = material(/* glsl */ `
void main() {
  vec3 n = normalize(vNormal);
  float up = n.y * .5 + .5;
  vec3 color = mix(mix(vec3(.50, .55, .61), vec3(.97, .98, 1.), up), mix(vec3(.05, .06, .08), vec3(.42, .47, .55), up * up), dark);
  float rim = pow(1. - abs(dot(n, normalize(vView))), 3.);
  color += rim * mix(.04, .22, dark);
  float near = exp(-length(vPos.xy - finger) * .09) * down;
  color = mix(color, BLUE, near * .5 * (1. - up * .4));
  gl_FragColor = vec4(color + grain(gl_FragCoord.xy), 1.);
}`);

/** The glass top: sky and HUD reflected in it, and light around the finger. */
const surface = material(/* glsl */ `
void main() {
  vec2 p = vPos.xy;
  float d = box(p, ${PAD});
  float edge = 1. - smoothstep(-.08, .06, d);
  vec2 uv = p / ${vec2(pad.width / 2, pad.height / 2)};
  vec3 color = mix(mix(vec3(.82, .855, .89), vec3(.965, .975, .985), uv.y * .5 + .5), mix(vec3(.035, .042, .058), vec3(.10, .12, .155), uv.y * .5 + .5), dark);
  // A softbox that slides with the view.
  float streak = p.x * .62 - p.y + tilt.y * 90. + 6.;
  color += smoothstep(17., 0., abs(streak)) * mix(.035, .04, dark) + smoothstep(4., 0., abs(streak - 23.)) * mix(.03, .025, dark);
  // The HUD, reflected: its rim, its tiles and the lit one.
  vec2 h = (p - vec2(tilt.y * 26., 14. - tilt.x * 20.)) * vec2(1., 1.5);
  float r = length(h);
  float a = atan(h.x, h.y);
  float tiles = smoothstep(.09, .22, abs(sin(a * 4. + 1.5708))) * smoothstep(9.5, 12.5, r) * smoothstep(23., 19., r);
  float disk = smoothstep(26., 21., r);
  float seen = open * smoothstep(-1.1, .9, uv.y);
  color = mix(color, mix(vec3(.45, .51, .58), vec3(.025, .03, .042), dark), disk * seen * mix(.36, .5, dark));
  color += tiles * seen * mix(.03, .035, dark);
  color = mix(color, BLUE, tiles * towards(h, .39) * lit * seen * mix(.6, .5, dark));
  // Touch: a glow that follows, a comet from where it started, a ring per tap.
  float f = length(p - finger);
  vec2 along = finger - origin;
  float t = clamp(dot(p - origin, along) / max(dot(along, along), .001), 0., 1.);
  float comet = exp(-length(p - origin - along * t) * .75) * t * smoothstep(1., 5., length(along));
  float glow = exp(-f * .2) * .55 + exp(-f * .55) * .5 + comet * .5;
  float ring = exp(-abs(length(p - origin) - ripple * 26.) * .9) * pow(1. - ripple, 1.6);
  vec3 light = mix(vec3(.16, .52, .93), BLUE, dark);
  color = mix(color, light, clamp(glow * down * mix(.75, .85, dark) + ring * .7, 0., 1.));
  // A thin polished edge, brighter at the back where the light is.
  color += smoothstep(-.55, -.1, d) * mix(.2, .07 + .3 * smoothstep(-.4, 1., uv.y), dark);
  gl_FragColor = vec4(color + grain(gl_FragCoord.xy), edge);
}`);

/** Behind the glass: its shadow and a bloom towards the chosen tile. */
const halo = material(/* glsl */ `
void main() {
  float r = length(vPos.xy) / ${(hud.size / 2).toFixed(2)};
  float out_ = max(r - .98, 0.);
  float shade = exp(-max(length(vPos.xy + vec2(0., 2.4)) / ${(hud.size / 2).toFixed(2)} - .96, 0.) * 7.) * mix(.3, .55, dark);
  float bloom = exp(-out_ * 6.) * (.1 + towards(vPos.xy, .5) * lit * .55) * mix(.6, 1., dark);
  float fade = smoothstep(1.5, 1.15, r) * open;
  gl_FragColor = vec4(mix(vec3(.04, .08, .13), BLUE, bloom / max(.001, bloom + shade * .6)), clamp(shade + bloom, 0., 1.) * fade);
}`);

/** The side of the glass disk. Light travels to it from the lit tile. */
const rim = material(/* glsl */ `
void main() {
  float depth = clamp(-vPos.z / 2.2, 0., 1.);
  float front = pow(1. - depth, 5.) + pow(depth, 9.) * .7;
  float side = towards(vPos.xy, .42) * lit;
  vec3 color = mix(vec3(.10, .115, .14), vec3(.72, .82, .93), front * .55);
  color = mix(color, BLUE, clamp(side * .9 + .12, 0., 1.));
  gl_FragColor = vec4(color, open * (.8 + side * .2));
}`, { side: DoubleSide });

/** Light from the finger to the HUD: a cone whose foot is under the finger. */
const beam = material(
  /* glsl */ `
varying float vSide;
void main() {
  float t = vPos.x, wave = .75 + .25 * cos(vPos.y * 3. + turn);
  float a = down * open * pow(1. - t, 1.35) * smoothstep(0., .04, t) * (.16 + .5 * vSide * lit) * wave;
  gl_FragColor = vec4(mix(vec3(.2, .56, .96), BLUE, dark), a * mix(.55, .62, dark));
}`,
  {
    side: DoubleSide,
    vertex: /* glsl */ `
uniform vec3 foot; uniform mat4 lid;
varying vec3 vPos, vNormal, vView; varying float vSide;
void main() {
  vec2 around = vec2(sin(position.y), cos(position.y));
  vec3 top = (lid * vec4(around * ${(hud.size * 0.46).toFixed(2)}, -1.5, 1.)).xyz;
  vec3 low = foot + vec3(around.x, 0., -around.y) * 2.4;
  vec3 p = mix(low, top, pow(position.x, 1.25));
  vPos = position; vSide = towards(around, .5); vNormal = vec3(0., 0., 1.); vView = vNormal;
  gl_Position = projectionMatrix * viewMatrix * modelMatrix * vec4(p, 1.);
}`,
  },
);

function roundedRect(width: number, height_: number, r: number): Shape {
  const x = width / 2;
  const y = height_ / 2;
  return new Shape()
    .moveTo(-x + r, -y)
    .lineTo(x - r, -y)
    .absarc(x - r, -y + r, r, -Math.PI / 2, 0, false)
    .lineTo(x, y - r)
    .absarc(x - r, y - r, r, 0, Math.PI / 2, false)
    .lineTo(-x + r, y)
    .absarc(-x + r, y - r, r, Math.PI / 2, Math.PI, false)
    .lineTo(-x, -y + r)
    .absarc(-x + r, -y + r, r, Math.PI, Math.PI * 1.5, false);
}

/** (t along the beam, angle around it) for the cone's vertex shader. */
function coneGeometry(rows = 20, columns = 72): BufferGeometry {
  const points: number[] = [];
  const index: number[] = [];
  for (let i = 0; i <= rows; i++)
    for (let j = 0; j <= columns; j++) {
      points.push(i / rows, (j / columns) * Math.PI * 2, 0);
      if (i < rows && j < columns) {
        const a = i * (columns + 1) + j;
        const b = a + columns + 1;
        index.push(a, b, a + 1, b, b + 1, a + 1);
      }
    }
  return new BufferGeometry().setAttribute("position", new BufferAttribute(new Float32Array(points), 3)).setIndex(index);
}

export function mount(scene: HTMLElement, view: View): Stage {
  const canvas = scene.querySelector<HTMLCanvasElement>("[data-canvas]")!;
  const renderer = new WebGLRenderer({ canvas, alpha: true, antialias: true, powerPreference: "low-power", failIfMajorPerformanceCaveat: true });
  renderer.outputColorSpace = LinearSRGBColorSpace; // the shaders write sRGB
  renderer.setClearColor(new Color(0), 0);

  // One unit is a hundredth of the scene's width, and the camera is CSS's.
  const camera = new PerspectiveCamera(2 * Math.atan((height / 2 + bleed) / perspective) * (180 / Math.PI), (100 + 2 * bleed) / (height + 2 * bleed), 20, 400);
  camera.position.z = perspective;
  const world = new Scene();
  const rig = new Group();
  world.add(rig);

  const add = (parent: Group, geometry: BufferGeometry, look: ShaderMaterial, z: number, order: number) => {
    const mesh = new Mesh(geometry, look);
    mesh.position.z = z;
    mesh.renderOrder = order;
    mesh.frustumCulled = false;
    parent.add(mesh);
    return mesh;
  };

  const base = new Group();
  base.position.set(0, -pad.y, pad.z);
  base.rotation.x = -pad.tilt * rad;
  add(base, new PlaneGeometry(pad.width + 36, pad.height + 36), floor, -THICK - 0.4, 0);
  body.depthWrite = true;
  const bevel = 0.35;
  add(
    base,
    new ExtrudeGeometry(roundedRect(pad.width - 2 * bevel, pad.height - 2 * bevel, pad.radius - bevel), {
      depth: THICK - 2 * bevel,
      bevelSize: bevel,
      bevelThickness: bevel,
      bevelSegments: 4,
      curveSegments: 20,
    }),
    body,
    -THICK + bevel,
    1,
  );
  add(base, new PlaneGeometry(pad.width + 1, pad.height + 1), surface, 0.02, 2);

  const disk = new Group();
  disk.position.set(0, -hud.y, hud.z);
  disk.rotation.x = -hud.tilt * rad;
  add(disk, new PlaneGeometry(hud.size * 1.6, hud.size * 1.6), halo, -3, 3);
  add(disk, new CylinderGeometry(hud.size / 2, hud.size / 2, 2.2, 160, 1, true).rotateX(Math.PI / 2).translate(0, 0, -1.1), rim, 0, 5);
  rig.add(base, disk);
  disk.updateMatrix();
  base.updateMatrix();

  const foot = { value: new Vector3() };
  beam.uniforms = { ...uniforms, foot, lid: { value: disk.matrix } };
  add(rig, coneGeometry(), beam, 0, 4);

  const night = matchMedia("(prefers-color-scheme: dark)");
  const calm = matchMedia("(prefers-reduced-motion: reduce)");
  const lean = { x: 0, y: 0 }; // where the pointer asks the view to turn
  let visible = true;
  let lost = false;
  let frame = 0;
  let last = 0;
  let taps = view.taps;

  function resize() {
    const ratio = Math.min(devicePixelRatio, 2);
    renderer.setPixelRatio(ratio);
    renderer.setSize(canvas.clientWidth, canvas.clientHeight, false);
    wake();
  }

  function draw(now: number) {
    frame = 0;
    const dt = Math.min(0.05, last ? (now - last) / 1000 : 1 / 60);
    last = now;
    let moving = false;
    /** Exponential approach; reports whether there is anything left to do. */
    const ease = (from: number, to: number, speed: number, rest = 0.002) => {
      const next = from + (to - from) * (1 - Math.exp(-dt * speed));
      if (Math.abs(to - next) < rest) return to;
      moving = true;
      return next;
    };
    const u = uniforms;
    if (view.taps !== taps) {
      taps = view.taps;
      u.ripple.value = 0;
      u.origin.value.set(view.origin.x, -view.origin.y);
      if (u.down.value < 0.05) u.finger.value.copy(u.origin.value);
    }
    if (u.ripple.value < 1) {
      u.ripple.value = Math.min(1, u.ripple.value + dt * 1.5);
      moving = true;
    }
    u.finger.value.set(ease(u.finger.value.x, view.finger.x, 30, 0.01), ease(u.finger.value.y, -view.finger.y, 30, 0.01));
    u.down.value = ease(u.down.value, view.down ? 1 : 0, view.down ? 18 : 7);
    u.turn.value = ease(u.turn.value, view.turn * rad, 18);
    u.lit.value = ease(u.lit.value, view.lit && view.open ? 1 : 0, 22);
    u.open.value = ease(u.open.value, view.open ? 1 : 0, 20);
    u.tilt.value.set(ease(u.tilt.value.x, lean.x, 7, 0.0004), ease(u.tilt.value.y, lean.y, 7, 0.0004));
    u.dark.value = night.matches ? 1 : 0;

    const { x, y } = u.tilt.value;
    rig.rotation.set(-x, y, 0);
    foot.value.set(u.finger.value.x, u.finger.value.y, 0.1).applyMatrix4(base.matrix);
    // The DOM planes turn in the same frame as the canvas.
    scene.style.setProperty("--rx", `${x}rad`);
    scene.style.setProperty("--ry", `${y}rad`);
    renderer.render(world, camera);
    if (moving) wake();
    else last = 0;
  }
  function wake() {
    if (!frame && visible && !lost && !document.hidden) frame = requestAnimationFrame(draw);
  }

  // Lean towards the pointer, a few degrees at most.
  const area = scene.closest<HTMLElement>("section") ?? scene;
  area.addEventListener(
    "pointermove",
    (event) => {
      if (event.pointerType !== "mouse" || calm.matches) return;
      const box = area.getBoundingClientRect();
      lean.y = ((event.clientX - box.left) / box.width - 0.5) * 0.2;
      lean.x = ((event.clientY - box.top) / box.height - 0.5) * -0.1;
      wake();
    },
    { passive: true },
  );
  area.addEventListener("pointerleave", () => {
    lean.x = lean.y = 0;
    wake();
  });

  new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting;
    if (!visible) {
      cancelAnimationFrame(frame);
      frame = last = 0;
    } else wake();
  }).observe(scene);
  document.addEventListener("visibilitychange", wake);
  night.addEventListener("change", wake);
  canvas.addEventListener("webglcontextlost", (event) => {
    event.preventDefault();
    lost = true;
    scene.classList.remove("live");
    scene.style.setProperty("--rx", "0rad");
    scene.style.setProperty("--ry", "0rad");
  });
  canvas.addEventListener("webglcontextrestored", () => {
    lost = false;
    scene.classList.add("live");
    wake();
  });
  new ResizeObserver(resize).observe(canvas);

  // Start from the still image's pose, then trade places with it.
  uniforms.turn.value = view.turn * rad;
  uniforms.lit.value = view.lit ? 1 : 0;
  uniforms.dark.value = night.matches ? 1 : 0;
  resize();
  requestAnimationFrame(() => requestAnimationFrame(() => scene.classList.add("live")));
  return { wake };
}

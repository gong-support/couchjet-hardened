import { ease, go } from "./motion";
import { fragment, vertex } from "./gloss.frag";

/**
 * Starts the backdrop on a canvas. Returns false when WebGL2 is missing, so the caller can
 * leave the poster showing. Pauses off screen and in a hidden tab; with reduced motion it
 * draws one still frame.
 */
export function startGloss(canvas: HTMLCanvasElement, host: HTMLElement): boolean {
  if (canvas.dataset.started) return false;
  canvas.dataset.started = "true";
  const gl = canvas.getContext("webgl2", { antialias: false, alpha: false, powerPreference: "low-power" });
  if (!gl) return false;

  const compile = (type: number, src: string) => {
    const shader = gl.createShader(type)!;
    gl.shaderSource(shader, src);
    gl.compileShader(shader);
    if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) {
      console.error(gl.getShaderInfoLog(shader));
      return null;
    }
    return shader;
  };
  const vs = compile(gl.VERTEX_SHADER, vertex);
  const fs = compile(gl.FRAGMENT_SHADER, fragment);
  if (!vs || !fs) return false;
  const program = gl.createProgram()!;
  gl.attachShader(program, vs);
  gl.attachShader(program, fs);
  gl.linkProgram(program);
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
    console.error(gl.getProgramInfoLog(program));
    return false;
  }
  gl.useProgram(program);
  gl.bindVertexArray(gl.createVertexArray());

  const lit = Number(canvas.dataset.lit) || 1;
  const u = (name: string) => gl.getUniformLocation(program, name);
  const loc = {
    size: u("uSize"), time: u("uTime"), lit: u("uLit"), seed: u("uSeed"), pointer: u("uPointer"),
    hold: u("uHold"), scale: u("uScale"), press: u("uPress"), pressAge: u("uPressAge"),
  };

  // A new picture every visit, like the app on every launch, always the liquid look (seed under
  // 0.8) the app's library shows. ?seed=0.3 pins it; 0.8 and up shows the blades.
  const pinned = Number(new URLSearchParams(location.search).get("seed"));
  const first = pinned > 0 ? pinned : Math.random() * 0.8;
  const seed: [number, number, number, number] = [first, Math.random(), Math.random(), Math.random()];

  const reduce = matchMedia("(prefers-reduced-motion: reduce)");
  let scale = 1;
  let width = 1;
  let height = 1;
  const resize = () => {
    scale = Math.min(window.devicePixelRatio || 1, 2);
    const rect = host.getBoundingClientRect();
    width = Math.max(1, Math.round(rect.width * scale));
    height = Math.max(1, Math.round(rect.height * scale));
    canvas.width = width;
    canvas.height = height;
    gl.viewport(0, 0, width, height);
  };

  // The light follows the pointer while it is over the hero and lets go when it leaves.
  const pointer = { x: 0, y: 0, tx: 0, ty: 0, hold: 0, target: 0 };
  let pressX = 0;
  let pressY = 0;
  let pressAt = -9;
  const local = (e: PointerEvent) => {
    const rect = host.getBoundingClientRect();
    return [(e.clientX - rect.left) * scale, (e.clientY - rect.top) * scale] as const;
  };
  host.addEventListener("pointermove", (e) => {
    if (e.pointerType !== "mouse") return;
    [pointer.tx, pointer.ty] = local(e);
    if (!pointer.target) [pointer.x, pointer.y] = [pointer.tx, pointer.ty];
    pointer.target = 1;
  });
  host.addEventListener("pointerleave", () => (pointer.target = 0));
  host.addEventListener("pointerdown", (e) => {
    if (e.pointerType !== "mouse") return;
    [pressX, pressY] = local(e);
    pressAt = performance.now() / 1000;
  });

  const start = performance.now();
  // Begin mid-drift so the first frame is already composed, not the shader's t = 0 state.
  const offset = 20 + seed[1] * 40;
  let last = start;
  const draw = (now: number) => {
    const dt = Math.min((now - last) / 1000, 0.1);
    last = now;
    const ease = 1 - Math.exp(-dt * 6);
    pointer.x += (pointer.tx - pointer.x) * ease;
    pointer.y += (pointer.ty - pointer.y) * ease;
    pointer.hold += (pointer.target - pointer.hold) * (1 - Math.exp(-dt * 3));
    const seconds = now / 1000;
    gl.uniform2f(loc.size, width, height);
    gl.uniform1f(loc.time, reduce.matches ? offset : (now - start) / 1000 + offset);
    gl.uniform1f(loc.lit, lit);
    gl.uniform4f(loc.seed, ...seed);
    gl.uniform2f(loc.pointer, pointer.x, pointer.y);
    gl.uniform1f(loc.hold, pointer.hold);
    gl.uniform1f(loc.scale, scale);
    gl.uniform2f(loc.press, pressX, pressY);
    gl.uniform1f(loc.pressAge, seconds - pressAt);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
  };

  let visible = true;
  let raf = 0;
  let lastFrame = 0;
  const loop = (now: number) => {
    raf = 0;
    if (!visible || document.hidden || reduce.matches) return;
    // 30 fps like the app: the drift is slow and the shader is not cheap at 2x.
    if (now - lastFrame >= 33) {
      lastFrame = now;
      draw(now);
    }
    raf = requestAnimationFrame(loop);
  };
  const kick = () => {
    if (!raf) raf = requestAnimationFrame(loop);
  };

  resize();
  draw(performance.now());
  go(canvas, { opacity: 1 }, { duration: 0.9, ease: ease.out });
  new ResizeObserver(() => {
    resize();
    draw(performance.now());
  }).observe(host);
  new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting;
    kick();
  }).observe(host);
  document.addEventListener("visibilitychange", kick);
  reduce.addEventListener("change", () => {
    draw(performance.now());
    kick();
  });
  kick();
  return true;
}

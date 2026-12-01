// One door to Motion (motion.dev) for every animation on the page.
// With reduced motion on, `go` jumps straight to the end state, so nothing moves and nothing is left half-drawn.
import { animate, hover, inView, press, scroll, stagger } from "motion";

export { animate, hover, inView, press, scroll, stagger };

export const reduced = () => matchMedia("(prefers-reduced-motion: reduce)").matches;

/** Named curves. `out` is a long, soft settle; `soft` a shorter one; `inOut` for loops. */
export const ease = {
  out: [0.16, 1, 0.3, 1],
  soft: [0.22, 1, 0.36, 1],
  roll: [0.2, 0.9, 0.2, 1],
  inOut: [0.45, 0, 0.55, 1],
  draw: [0.5, 0, 0.15, 1],
  ui: [0.23, 1, 0.32, 1],
  hover: [0.25, 0.1, 0.25, 1],
} as const;

type Target = Parameters<typeof animate>[0];
type Props = Record<string, unknown>;

const calm = new Set(["opacity", "color", "backgroundColor", "filter"]);

/** Animate. With reduced motion, only fades play (short); everything that moves jumps to its end state. */
export function go(target: Target, props: Props, opts: Props = {}) {
  if (!reduced()) return animate(target as never, props as never, opts as never);
  const fade: Props = {};
  const jump: Props = {};
  for (const [k, v] of Object.entries(props)) (calm.has(k) ? fade : jump)[k] = v;
  if (Object.keys(jump).length) animate(target as never, jump as never, { duration: 0 } as never);
  return animate(target as never, fade as never, { duration: 0.15, ease: "linear" } as never);
}

/** Put an element in a state with no animation. */
export const set = (target: Target, props: Props) => animate(target as never, props as never, { duration: 0 } as never);

/** A calm spring: settles without a visible bounce unless `bounce` is raised. */
export const spring = (visualDuration = 0.5, bounce = 0) => ({ type: "spring", visualDuration, bounce });

/**
 * Press feedback: the element sinks to `sunk` while held and returns to `rest` on release.
 * `rest` is set up front: from a computed `none`, Motion would start a scale from zero.
 */
export function pressable(el: HTMLElement, sunk = "scale(0.97)", rest = "scale(1)") {
  set(el, { transform: rest });
  press(el, () => {
    go(el, { transform: sunk }, { duration: 0.12, ease: ease.ui });
    return () => go(el, { transform: rest }, { duration: 0.16, ease: ease.ui });
  });
}

/** The chevron of a <details> turns over as it opens and closes. */
export function turnOnToggle(details: HTMLDetailsElement, chevron: Element | null) {
  if (chevron) details.addEventListener("toggle", () => go(chevron, { rotate: details.open ? 180 : 0 }, spring(0.35, 0)));
}

/** Run an endless animation only while `el` is on screen: started on first sight, paused whenever it leaves. */
export function whileSeen(el: Element, start: () => { play(): void; pause(): void }) {
  let loop: ReturnType<typeof start> | undefined;
  inView(el, () => {
    if (loop) loop.play();
    else loop = start();
    return () => loop!.pause();
  });
}

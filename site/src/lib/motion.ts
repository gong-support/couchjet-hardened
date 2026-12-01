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
} as const;

type Target = Parameters<typeof animate>[0];
type Props = Record<string, unknown>;

/** Animate, or jump to the end if the visitor asked for less motion. */
export function go(target: Target, props: Props, opts: Props = {}) {
  return animate(target as never, props as never, (reduced() ? { duration: 0 } : opts) as never);
}

/** Put an element in a state with no animation. */
export const set = (target: Target, props: Props) => go(target, props, { duration: 0 });

/** A calm spring: settles without a visible bounce unless `bounce` is raised. */
export const spring = (visualDuration = 0.5, bounce = 0) => ({ type: "spring", visualDuration, bounce });

/** The chevron of a <details> turns over as it opens and closes. */
export function turnOnToggle(details: HTMLDetailsElement, chevron: Element | null) {
  if (chevron) details.addEventListener("toggle", () => go(chevron, { rotate: details.open ? 180 : 0 }, spring(0.35, 0.15)));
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

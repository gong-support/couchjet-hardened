// Client entry. Markup declares events with data attributes, so components never touch a vendor:
//   data-track="download_click" data-track-platform="Mac"   (fires on click)
//   data-track-on="toggle"                                  (fire on open instead of click)
import { initAnalytics, track } from "../lib/analytics";
import type { EventProps } from "../lib/analytics/types";

function fire(el: HTMLElement, event: string) {
  const props: EventProps = {};
  for (const [k, v] of Object.entries(el.dataset)) {
    if (k.startsWith("track") && k.length > 5 && k !== "trackOn" && v !== undefined) props[k[5].toLowerCase() + k.slice(6)] = v;
  }
  track(event, props);
}

document.addEventListener("click", (e) => {
  if (!(e.target instanceof Element)) return;
  const el = e.target.closest("[data-track]:not([data-track-on])");
  if (el instanceof HTMLElement && el.dataset.track) fire(el, el.dataset.track);
});

// `toggle` does not bubble, so listen in the capture phase.
document.addEventListener(
  "toggle",
  (e) => {
    const el = e.target;
    if (el instanceof HTMLDetailsElement && el.open && el.dataset.trackOn === "toggle" && el.dataset.track) fire(el, el.dataset.track);
  },
  true,
);

initAnalytics().catch((err) => console.error("analytics init failed", err));

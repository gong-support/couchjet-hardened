import type { AnalyticsProvider } from "./types";

const key: string | undefined = import.meta.env.PUBLIC_POSTHOG_KEY;
/** US cloud by default. EU: https://eu.i.posthog.com. Or your reverse proxy. */
const apiHost: string = import.meta.env.PUBLIC_POSTHOG_HOST || "https://us.i.posthog.com";

type Client = (typeof import("posthog-js"))["default"];
let client: Client | undefined;

export const posthogProvider: AnalyticsProvider = {
  async init() {
    if (!key) return; // no key (dev, forks, previews): collect nothing
    const { default: posthog } = await import("posthog-js");
    client = posthog;
    posthog.init(key, {
      api_host: apiHost,
      defaults: "2026-08-30", // pageview + pageleave on history changes
      // Needs "Cookieless server hash mode" on in PostHog project settings, else events are dropped.
      cookieless_mode: "always",
      person_profiles: "identified_only",
      autocapture: false,
      disable_session_recording: true,
      respect_dnt: true,
    });
  },
  capture(event, props) {
    client?.capture(event, props);
  },
};

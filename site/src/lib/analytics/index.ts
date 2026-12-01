// The only file that names a vendor. To switch analytics, write a provider
// next to posthog.ts that implements AnalyticsProvider and change this import.
import { posthogProvider as provider } from "./posthog";
import type { EventProps } from "./types";

export const initAnalytics = () => provider.init();
export const track = (event: string, props?: EventProps) => provider.capture(event, props);

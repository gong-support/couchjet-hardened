export type EventProps = Record<string, string | number | boolean>;

/** What the site needs from an analytics vendor. Implement this to swap providers. */
export interface AnalyticsProvider {
  /** Start the vendor SDK. Pageviews are the provider's job. Must be safe to call once. */
  init(): Promise<void>;
  /** Record one named event. */
  capture(event: string, props?: EventProps): void;
}

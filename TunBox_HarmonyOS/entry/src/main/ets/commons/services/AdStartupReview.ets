import { FeatureModules } from './FeatureModules';
import { RouteLogRecord } from './RouteLogRecord';

const STARTUP_WINDOW_MS: number = 7000;
const MAX_REVIEW_DOMAINS: number = 8;

export class AdStartupCandidate {
  readonly domain: string;
  readonly firstMs: number;

  constructor(domain: string, firstMs: number) {
    this.domain = domain;
    this.firstMs = firstMs;
  }
}

export class AdStartupReview {
  static appNameHint(rows: RouteLogRecord[]): string {
    let unicomClient = false;
    let unicomService = false;
    for (const row of rows) {
      if (row.interrupted || row.failed) { continue; }
      const host = FeatureModules.destinationDomain(row.destination);
      unicomClient = unicomClient || FeatureModules.matchesSuffix(host, '10010.com');
      unicomService = unicomService || FeatureModules.matchesSuffix(host, 'chinaunicom.cn');
    }
    return unicomClient && unicomService ? '中国联通' : '';
  }

  static usableSample(rows: RouteLogRecord[], app: string): boolean {
    return !rows.some((row: RouteLogRecord): boolean => row.interrupted)
      && rows.some((row: RouteLogRecord): boolean => !row.failed &&
        (app.length === 0 || row.app === app || row.app.length === 0) &&
        FeatureModules.destinationDomain(row.destination).length > 0);
  }

  static compare(opening: RouteLogRecord[], home: RouteLogRecord[], app: string): string[] {
    const homeDomains = new Set<string>();
    // Exclude any home-page domain even when a connection has no app attribution.
    for (const row of home) { homeDomains.add(FeatureModules.destinationDomain(row.destination)); }
    const findings = new Map<string, number>();
    for (const row of opening) {
      if (row.failed || row.interrupted || (app.length > 0 && row.app !== app)) { continue; }
      const host = FeatureModules.destinationDomain(row.destination);
      if (!host || homeDomains.has(host) || FeatureModules.protectsRule(host, false)) { continue; }
      const score = FeatureModules.adSignal(host).length > 0 ? 2 : AdStartupReview.isMediaCandidate(host) ? 1 : 0;
      if (score > 0) { findings.set(host, score); }
    }
    return Array.from(findings.keys()).sort((a: string, b: string): number =>
      (findings.get(b) ?? 0) - (findings.get(a) ?? 0) || a.localeCompare(b)).slice(0, MAX_REVIEW_DOMAINS);
  }

  static appScope(rows: RouteLogRecord[], selectedApp: string): string {
    if (selectedApp.length > 0) { return selectedApp; }
    const apps = new Set<string>();
    for (const row of rows) {
      if (!row.interrupted && row.app.length > 0) { apps.add(row.app); }
    }
    return apps.size === 1 ? Array.from(apps)[0] : '';
  }

  static shortlist(rows: RouteLogRecord[], app: string): AdStartupCandidate[] {
    const traffic = rows.filter((row: RouteLogRecord): boolean =>
      !row.interrupted && (app.length === 0 || row.app === app));
    if (traffic.length === 0 || rows.some((row: RouteLogRecord): boolean => row.interrupted)) { return []; }
    const start = traffic.reduce((earliest: number, row: RouteLogRecord): number => Math.min(earliest, row.receivedAt),
      traffic[0].receivedAt);
    const after = new Set<string>();
    const first = new Map<string, number>();
    let hasSteadyTraffic = false;
    for (const row of traffic) {
      const host = FeatureModules.destinationDomain(row.destination);
      if (host.length === 0) { continue; }
      const elapsed = row.receivedAt - start;
      if (elapsed >= STARTUP_WINDOW_MS) {
        after.add(host);
        hasSteadyTraffic = hasSteadyTraffic || !row.failed;
      } else if (!row.failed && AdStartupReview.isMediaCandidate(host)) {
        first.set(host, Math.min(first.get(host) ?? elapsed, elapsed));
      }
    }
    if (!hasSteadyTraffic) { return []; }
    return Array.from(first.entries()).filter((entry: [string, number]): boolean => !after.has(entry[0]))
      .map((entry: [string, number]): AdStartupCandidate => new AdStartupCandidate(entry[0], entry[1]))
      .sort((a: AdStartupCandidate, b: AdStartupCandidate): number => a.firstMs - b.firstMs || a.domain.localeCompare(b.domain))
      .slice(0, MAX_REVIEW_DOMAINS);
  }

  private static isMediaCandidate(host: string): boolean {
    return !FeatureModules.protectsRule(host, false) && FeatureModules.adSignal(host).length === 0
      && host.split('.').slice(0, -2).some((part: string): boolean =>
        /^(?:img|image|cdn|oss|asset|static|media|pic|video)s?\d*$/.test(part));
  }
}

import { FeatureModules } from './FeatureModules';
import { GitHubAdRuleImport } from './GitHubAdRuleImport';

const AVENUE_RULES_URL = 'https://raw.githubusercontent.com/TG-Twilight/AWAvenue-Ads-Rule/main/AWAvenue-Ads-Rule.txt';
const CACHE_TTL_MS = 24 * 60 * 60 * 1000;

/** Supplies exact-host suggestions for capture review. Rules are never installed from this list. */
export class CaptureAdCatalog {
  private static cached: CaptureAdCatalog | null = null;
  private static loadedAt: number = 0;
  private readonly blocked: Set<string> = new Set();
  private readonly allowed: Set<string> = new Set();

  static parse(source: string): CaptureAdCatalog {
    const catalog = new CaptureAdCatalog();
    for (const raw of source.split('\n')) {
      const line = raw.trim();
      // An exception for even one request makes the host unsuitable for whole-host suggestions.
      const exception = /^@@\|\|([a-z0-9.-]+)(?:\^|\/|$)/i.exec(line);
      const block = /^\|\|([a-z0-9.-]+)\^$/i.exec(line);
      const match = exception ?? block;
      if (match === null) { continue; }
      const domain = FeatureModules.normalizeDomain(match[1]);
      if (domain.length > 0) {
        (exception === null ? catalog.blocked : catalog.allowed).add(domain);
      }
    }
    return catalog;
  }

  static async load(): Promise<CaptureAdCatalog | null> {
    if (CaptureAdCatalog.cached !== null && Date.now() - CaptureAdCatalog.loadedAt < CACHE_TTL_MS) {
      return CaptureAdCatalog.cached;
    }
    try {
      const catalog = CaptureAdCatalog.parse(await GitHubAdRuleImport.download(AVENUE_RULES_URL));
      if (catalog.blocked.size > 0) {
        CaptureAdCatalog.cached = catalog;
        CaptureAdCatalog.loadedAt = Date.now();
      }
    } catch (_error) {
      // Reuse the last valid list for this process when GitHub is unavailable.
    }
    return CaptureAdCatalog.cached;
  }

  excludes(domain: string): boolean {
    let current = domain;
    while (current.length > 0) {
      if (this.allowed.has(current)) { return true; }
      const dot = current.indexOf('.');
      if (dot < 0) { return false; }
      current = current.slice(dot + 1);
    }
    return false;
  }

  matches(domain: string): boolean { return this.blocked.has(domain) && !this.excludes(domain); }
}

import { SiteRoutingPolicy } from './SiteRoutingPolicy';

export class SubscriptionDomainRule {
  readonly domain: string;
  readonly suffix: boolean;
  readonly target: string;

  constructor(domain: string, suffix: boolean, target: string) {
    this.domain = SiteRoutingPolicy.normalize(domain);
    this.suffix = suffix;
    this.target = target;
  }

  key(): string { return (this.suffix ? 'DOMAIN-SUFFIX,' : 'DOMAIN,') + this.domain; }

  line(): string { return this.key() + ',' + this.target; }

  static validTarget(name: string): boolean {
    return name.length > 0 && name.trim() === name && !/[,\r\n]/.test(name);
  }

  valid(): boolean {
    return SiteRoutingPolicy.domainError(this.domain).length === 0 && SubscriptionDomainRule.validTarget(this.target);
  }

  static nodeTargets(config: Record<string, Object>): string[] {
    const raw = config['proxies'];
    const names: string[] = [];
    if (!Array.isArray(raw)) { return names; }
    for (const value of raw as Object[]) {
      if (value === null || typeof value !== 'object') { continue; }
      const node = value as Record<string, Object>;
      const name = node['name'];
      if (typeof name === 'string' && name !== 'DIRECT' && SubscriptionDomainRule.validTarget(name)
        && !names.includes(name)) {
        names.push(name);
      }
    }
    return names;
  }

  static activeLines(rules: SubscriptionDomainRule[], targets: string[]): string[] {
    const available = new Set(targets);
    return rules.filter((rule: SubscriptionDomainRule): boolean =>
      rule.valid() && (rule.target === 'DIRECT' || available.has(rule.target)))
      .sort((a: SubscriptionDomainRule, b: SubscriptionDomainRule): number =>
        Number(a.suffix) - Number(b.suffix) || b.domain.length - a.domain.length)
      .map((rule: SubscriptionDomainRule): string => rule.line());
  }
}

import { AppSettings, FeatureModulePresetRule, FeatureModuleSetting } from '../models/AppSettings';
import { SiteRoutingPolicy } from './SiteRoutingPolicy';

export class FeatureModule {
  readonly id: string;
  readonly title: string;
  readonly preset: FeatureModulePresetRule[];
  readonly generated: boolean;

  constructor(id: string, title: string, preset: FeatureModulePresetRule[], generated: boolean = false) {
    this.id = id;
    this.title = title;
    this.preset = preset;
    this.generated = generated;
  }
}

export class FeatureModules {
  static readonly GENERATED_PREFIX: string = 'capture-';
  // AdGuardFilters MobileFilter/sections/adservers.txt. Used for log hints only.
  private static readonly AD_NETWORKS: string[] = [
    'doubleclick.net', 'googlesyndication.com', 'admobclick.com', 'applovin.com',
    'unityads.unity3d.com', 'iads.unity3d.com', 'pgdt.gtimg.cn', 'pos.baidu.com',
    'pangolin-sdk-toutiao.com', 'pangolin-sdk-toutiao-b.com', 'pangolin-sdk-toutiao1.com', 'pglstatp-toutiao.com'
  ];
  // home-dns-adblock docs/domain-list.md distinguishes these from ad delivery.
  private static readonly PLAYBACK_HOSTS: string[] = [
    'qznovelvod.com', 'fqnovelvod.com', 'byteimg.com', 'snssdk.com', 'is.snssdk.com', 'security-lq.snssdk.com',
    'gecko.snssdk.com', 'api3-normal-sinfonlinea.fqnovel.com', 'api5-normal-sinfonlinea.fqnovel.com'
  ];
  static readonly HONGGUO: FeatureModule = new FeatureModule('hongguo-ads', '红果短剧去广告', [
    // Observed going direct while a Hongguo inter-episode ad was visible.
    new FeatureModulePresetRule('v13-reading-ad.qznovelvod.com', false, true),
    new FeatureModulePresetRule('v5-se-sjy-daily-reading-ad.qznovelvod.com', false, true),
    // The earlier preset is available for editing with these rules disabled.
    new FeatureModulePresetRule('api-access.pangolin-sdk-toutiao.com', false, false),
    new FeatureModulePresetRule('api-access.pangolin-sdk-toutiao1.com', false, false),
    new FeatureModulePresetRule('log-api.pangolin-sdk-toutiao.com', false, false),
    new FeatureModulePresetRule('p6-ad-sign.byteimg.com', false, false),
    new FeatureModulePresetRule('p9-ad-sign.byteimg.com', false, false),
    new FeatureModulePresetRule('ads0-normal-lq.zijieapi.com', false, false),
    new FeatureModulePresetRule('ads1-normal-lq.zijieapi.com', false, false),
    new FeatureModulePresetRule('ads2-normal-lq.zijieapi.com', false, false),
    new FeatureModulePresetRule('ads3-normal-lq.zijieapi.com', false, false),
    new FeatureModulePresetRule('ads4-normal-lq.zijieapi.com', false, false),
    new FeatureModulePresetRule('ads5-normal-lq.zijieapi.com', false, false),
    new FeatureModulePresetRule('effect.snssdk.com', false, false),
    new FeatureModulePresetRule('i.snssdk.com', false, false),
    new FeatureModulePresetRule('is.snssdk.com', false, false),
    new FeatureModulePresetRule('i-lq-snssdk.com', false, false),
    new FeatureModulePresetRule('mcs.snssdk.com', false, false),
    new FeatureModulePresetRule('security-lq.snssdk.com', false, false),
    new FeatureModulePresetRule('pangolin-sdk-toutiao.com', true, false),
    new FeatureModulePresetRule('pangolin-sdk-toutiao-b.com', true, false),
    new FeatureModulePresetRule('pglstatp-toutiao.com', true, false),
    new FeatureModulePresetRule('ads3-normal.zijieapi.com', true, false),
    new FeatureModulePresetRule('ads5-normal.zijieapi.com', true, false)
  ]);
  static readonly BUILT_IN: FeatureModule[] = [FeatureModules.HONGGUO];

  static list(saved: Record<string, FeatureModuleSetting>): FeatureModule[] {
    const modules = FeatureModules.BUILT_IN.map((module: FeatureModule): FeatureModule => {
      const title = saved[module.id]?.title ?? '';
      return title.length > 0 ? new FeatureModule(module.id, title, module.preset, false) : module;
    });
    for (const id of Object.keys(saved)) {
      const setting = saved[id];
      if (id.startsWith(FeatureModules.GENERATED_PREFIX) && setting.title.length > 0) {
        modules.push(new FeatureModule(id, setting.title, [], true));
      }
    }
    return modules;
  }

  static normalizeDomain(value: string): string {
    const domain = SiteRoutingPolicy.normalize(value);
    return domain.includes('.') && SiteRoutingPolicy.domainError(domain).length === 0 ? domain : '';
  }

  static destinationDomain(destination: string): string {
    return FeatureModules.normalizeDomain(destination.replace(/:\d+$/, ''));
  }

  static presetRules(module: FeatureModule, override: FeatureModulePresetRule[] | null): FeatureModulePresetRule[] {
    return override ?? module.preset;
  }

  static canEnablePreset(rule: FeatureModulePresetRule): boolean {
    const domain = FeatureModules.normalizeDomain(rule.domain);
    return domain.length > 0 && !FeatureModules.protectsRule(domain, rule.suffix);
  }

  static setPresetsEnabled(rules: FeatureModulePresetRule[], enabled: boolean): FeatureModulePresetRule[] {
    return rules.map((rule: FeatureModulePresetRule): FeatureModulePresetRule =>
      new FeatureModulePresetRule(rule.domain, rule.suffix, enabled && FeatureModules.canEnablePreset(rule)));
  }

  static effectiveRules(module: FeatureModule, state: FeatureModuleSetting): FeatureModulePresetRule[] {
    const rules = FeatureModules.presetRules(module, state.presetRules ?? null).concat(
      state.domains.map((domain: string): FeatureModulePresetRule => new FeatureModulePresetRule(domain, false, true)));
    const emitted = new Set<string>();
    const active: FeatureModulePresetRule[] = [];
    for (const rule of rules) {
      const host = FeatureModules.normalizeDomain(rule.domain);
      if (!rule.enabled || host.length === 0 || FeatureModules.protectsRule(host, rule.suffix)) { continue; }
      const key = `${host}|${rule.suffix}`;
      if (!emitted.has(key)) {
        emitted.add(key);
        active.push(new FeatureModulePresetRule(host, rule.suffix, true));
      }
    }
    return active;
  }

  static fastDnsDomains(settings: AppSettings, proxyServers: string[]): string[] {
    if (settings.proxyMode === 'direct' || settings.proxyMode === 'global') { return []; }
    const exceptions = FeatureModules.normalizedDomains(settings.forceDirectSites.concat(settings.forceProxySites,
      settings.forceBlockSites));
    const endpoints = new Set<string>(FeatureModules.normalizedDomains(proxyServers));
    const domains = new Set<string>();
    for (const module of FeatureModules.list(settings.featureModules)) {
      const state = settings.featureModules[module.id];
      if (!module.generated || !state?.enabled || state.origin !== 'capture' || !state.fastDnsReject) { continue; }
      for (const rule of FeatureModules.effectiveRules(module, state)) {
        if (!rule.suffix && !endpoints.has(rule.domain) && !exceptions.some((host: string): boolean =>
          FeatureModules.matchesSuffix(rule.domain, host))) { domains.add(rule.domain); }
      }
    }
    return Array.from(domains);
  }

  static normalizedDomains(domains: string[]): string[] {
    return Array.from(new Set(domains
      .map((domain: string): string => FeatureModules.normalizeDomain(domain))
      .filter((domain: string): boolean => domain.length > 0)));
  }

  static matchesSuffix(domain: string, suffix: string): boolean {
    return domain === suffix || domain.endsWith('.' + suffix);
  }

  static protectsPlayback(domain: string): boolean {
    if (FeatureModules.PLAYBACK_HOSTS.includes(domain)) { return true; }
    const host = domain.split('.')[0];
    return ((FeatureModules.matchesSuffix(domain, 'qznovelvod.com')
      || FeatureModules.matchesSuffix(domain, 'fqnovelvod.com')) && /^v\d+-(?:[a-z0-9]+-)*reading-video$/.test(host))
      || (FeatureModules.matchesSuffix(domain, 'byteimg.com') && /^p\d+-novel-sign$/.test(host));
  }

  static protectsRule(domain: string, suffix: boolean): boolean {
    return FeatureModules.protectsPlayback(domain) || (suffix && FeatureModules.PLAYBACK_HOSTS.some(
      (protectedHost: string): boolean => FeatureModules.matchesSuffix(protectedHost, domain)));
  }

  static ruleMatches(rule: FeatureModulePresetRule, domain: string): boolean {
    return rule.suffix ? FeatureModules.matchesSuffix(domain, rule.domain) : domain === rule.domain;
  }

  static knownAdSignal(destination: string): string {
    const domain = FeatureModules.destinationDomain(destination);
    if (domain.length === 0 || FeatureModules.protectsPlayback(domain)) { return ''; }
    // Listed in AWAvenue-Ads-Rule. Exact match avoids treating other Unicom services as ads.
    if (domain === 'smartad.10010.com') { return '联通广告域名特征'; }
    const host = domain.split('.')[0];
    // home-dns-adblock docs/domain-list.md: full episodes use a different host pattern.
    if (FeatureModules.matchesSuffix(domain, 'qznovelvod.com') && /^v\d+-(?:[a-z0-9]+-)*reading-ad$/.test(host)) {
      return '广告视频域名特征';
    }
    if (FeatureModules.matchesSuffix(domain, 'byteimg.com') && /^p\d+-ad-sign$/.test(host)) {
      return '广告素材签名特征';
    }
    if (FeatureModules.matchesSuffix(domain, 'zijieapi.com') && /^ads\d+-normal(?:-|$)/.test(host)) {
      return '字节广告投放特征';
    }
    if (FeatureModules.AD_NETWORKS.some((suffix: string): boolean => FeatureModules.matchesSuffix(domain, suffix))) {
      return '常见广告平台域名';
    }
    return '';
  }

  static adSignal(destination: string): string {
    const domain = FeatureModules.destinationDomain(destination);
    if (!domain || FeatureModules.protectsPlayback(domain)) { return ''; }
    const known = FeatureModules.knownAdSignal(domain);
    if (known.length > 0) { return known; }
    if (/(?:^|[.-])(?:ads?\d*|adserver\d*|adserving|adnetwork|adsdk|adx|adtech|adtrack|pagead|googleads|admob|prebid)(?=[.-])/
      .test(domain)) {
      return '域名含广告相关字段';
    }
    return '';
  }

}

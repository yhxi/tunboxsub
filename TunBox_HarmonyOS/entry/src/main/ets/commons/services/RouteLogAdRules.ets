import { AppSettings, FeatureModulePresetRule, FeatureModuleSetting } from '../models/AppSettings';
import { FeatureRuleApply } from './FeatureRuleApply';
import { FeatureModule, FeatureModules } from './FeatureModules';
import { SettingsService } from './SettingsService';
import { SiteRoutingPolicy } from './SiteRoutingPolicy';

export class LogAdRuleChange {
  moduleId: string = '';
  domain: string = '';
  added: boolean = false;
  enabledByAction: boolean = false;
  writtenDomains: string[] = [];
}

export class LogAdRuleResult {
  message: string = '';
  change: LogAdRuleChange | null = null;
}

export class LogAdCollectionEntry {
  moduleId: string = '';
  title: string = '';
  domain: string = '';
  enabled: boolean = false;
}

export class LogAdRuleOrigin extends LogAdCollectionEntry {
  preset: boolean = false;
  suffix: boolean = false;
}

export class LogAdApplyState {
  message: string = '';
  pending: boolean = false;
  changed: boolean = false;
}

export class RouteLogAdRules {
  private static siteExceptions(settings: AppSettings): string[] {
    return settings.forceDirectSites.concat(settings.forceProxySites)
      .map((site: string): string => FeatureModules.normalizeDomain(site))
      .filter((site: string): boolean => site.length > 0);
  }

  static remainingCoverage(settings: AppSettings, destination: string): string[] {
    const host = FeatureModules.destinationDomain(destination);
    if (host.length === 0 || RouteLogAdRules.siteExceptions(settings).some(
      (site: string): boolean => FeatureModules.matchesSuffix(host, site))) { return []; }
    const titles: string[] = [];
    for (const module of FeatureModules.list(settings.featureModules)) {
      const state = settings.featureModules[module.id];
      if (state?.enabled === true && FeatureModules.effectiveRules(module, state).some(
        (rule: FeatureModulePresetRule): boolean => FeatureModules.ruleMatches(rule, host))) {
        titles.push(module.title);
      }
    }
    return titles;
  }

  static locate(settings: AppSettings, destination: string, loggedRule: string): LogAdRuleOrigin | null {
    const domain = FeatureModules.destinationDomain(destination);
    const match = /^(domain|domainsuffix|domain-suffix)\(([^()]+)\)$/i.exec(loggedRule.trim());
    if (domain.length === 0 || match === null) { return null; }
    const ruleDomain = FeatureModules.normalizeDomain(match[2]);
    const suffix = match[1].toLowerCase() !== 'domain';
    if (ruleDomain.length === 0 || !(suffix ? FeatureModules.matchesSuffix(domain, ruleDomain) : domain === ruleDomain)) {
      return null;
    }
    const exceptions = RouteLogAdRules.siteExceptions(settings);
    // A suffix with a site exception is emitted as an AND rule, with a different logged type.
    if (exceptions.some((site: string): boolean => FeatureModules.matchesSuffix(ruleDomain, site)
      || (suffix && FeatureModules.matchesSuffix(site, ruleDomain)))) { return null; }
    for (const module of FeatureModules.list(settings.featureModules)) {
      const state = settings.featureModules[module.id];
      if (state?.enabled !== true || !FeatureModules.effectiveRules(module, state).some(
        (rule: FeatureModulePresetRule): boolean => rule.domain === ruleDomain && rule.suffix === suffix)) { continue; }
      const origin = new LogAdRuleOrigin();
      origin.moduleId = module.id;
      origin.title = module.title;
      origin.domain = ruleDomain;
      origin.suffix = suffix;
      origin.enabled = true;
      origin.preset = FeatureModules.presetRules(module, state.presetRules ?? null).some(
        (rule: FeatureModulePresetRule): boolean => rule.enabled && rule.suffix === suffix
          && FeatureModules.normalizeDomain(rule.domain) === ruleDomain);
      return origin;
    }
    return null;
  }

  static async disableMatched(origin: LogAdRuleOrigin, destination: string, loggedRule: string): Promise<LogAdApplyState> {
    let changed = false;
    let coverage: string[] = [];
    await SettingsService.patchSettings((settings: AppSettings): boolean => {
      const current = RouteLogAdRules.locate(settings, destination, loggedRule);
      if (current === null || current.moduleId !== origin.moduleId || current.preset !== origin.preset
        || current.suffix !== origin.suffix || current.domain !== origin.domain) { return false; }
      const state = settings.featureModules[current.moduleId];
      const module = FeatureModules.list(settings.featureModules).find((item: FeatureModule): boolean =>
        item.id === current.moduleId);
      if (state === undefined || module === undefined) { return false; }
      if (current.preset) {
        state.presetRules = FeatureModules.presetRules(module, state.presetRules ?? null)
          .map((rule: FeatureModulePresetRule): FeatureModulePresetRule => rule.suffix === current.suffix
            && FeatureModules.normalizeDomain(rule.domain) === current.domain
            ? new FeatureModulePresetRule(rule.domain, rule.suffix, false) : rule);
      } else {
        state.domains = state.domains.filter((host: string): boolean => FeatureModules.normalizeDomain(host) !== current.domain);
      }
      if (module.generated && FeatureModules.effectiveRules(module, state).length === 0) { state.enabled = false; }
      coverage = RouteLogAdRules.remainingCoverage(settings, destination);
      changed = true;
      return true;
    });
    if (!changed) {
      const result = new LogAdApplyState();
      result.message = '规则已变更，请重新查看来源。';
      return result;
    }
    const result = await RouteLogAdRules.applyPending();
    result.changed = true;
    result.message = (result.pending ? '' : `已停用「${origin.title}」中的这条规则。`) + result.message;
    if (coverage.length > 0) {
      result.message += ` 当前设置中，「${coverage.join('」「')}」仍有规则覆盖此域名。`;
    }
    return result;
  }

  static async applyPending(): Promise<LogAdApplyState> {
    return RouteLogAdRules.applyState(true);
  }

  static async create(moduleId: string, name: string, domains: string[],
    presetRules: FeatureModulePresetRule[] = [], sourceUrl: string = '',
    details: FeatureModuleSetting | null = null): Promise<boolean> {
    const title = name.trim();
    const hosts = FeatureModules.normalizedDomains(domains);
    if (!moduleId.startsWith(FeatureModules.GENERATED_PREFIX) || title.length === 0
      || title.length > FeatureModuleSetting.MAX_TITLE || (hosts.length === 0 && presetRules.length === 0)
      || hosts.length > FeatureModuleSetting.MAX_DOMAINS
      || presetRules.length > FeatureModuleSetting.MAX_PRESET_RULES
      || hosts.some((host: string): boolean => FeatureModules.protectsPlayback(host))) { return false; }
    let created = false;
    await SettingsService.patchSettings((settings: AppSettings): boolean => {
      const reserved = FeatureModules.BUILT_IN.filter((module: FeatureModule): boolean =>
        settings.featureModules[module.id] === undefined).length;
      if (settings.featureModules[moduleId] !== undefined
        || Object.keys(settings.featureModules).length + reserved >= FeatureModuleSetting.MAX_SAVED) { return false; }
      const setting = new FeatureModuleSetting();
      setting.title = title;
      setting.sourceUrl = sourceUrl;
      setting.updatedAt = Date.now();
      setting.description = details?.description ?? '';
      setting.version = details?.version ?? '';
      setting.origin = details?.origin ?? (sourceUrl.length > 0 ? 'github' : 'capture');
      setting.sourceRuleKeys = details?.sourceRuleKeys ?? null;
      setting.domains = hosts;
      setting.presetRules = presetRules.length > 0 ? presetRules : null;
      setting.enabled = details?.enabled === true && (hosts.length > 0
        || presetRules.some((rule: FeatureModulePresetRule): boolean => rule.enabled && FeatureModules.canEnablePreset(rule)));
      settings.featureModules[moduleId] = setting;
      created = true;
      return true;
    });
    if (created) { await SettingsService.flushNow(); }
    return created;
  }

  static collection(settings: AppSettings): LogAdCollectionEntry[] {
    const entries: LogAdCollectionEntry[] = [];
    for (const module of FeatureModules.list(settings.featureModules)) {
      const stored = settings.featureModules[module.id];
      if (stored === undefined) { continue; }
      for (const domain of FeatureModules.normalizedDomains(stored.domains)) {
        const entry = new LogAdCollectionEntry();
        entry.moduleId = module.id;
        entry.title = module.title;
        entry.domain = domain;
        entry.enabled = stored.enabled;
        entries.push(entry);
      }
    }
    return entries;
  }

  static async remove(entry: LogAdCollectionEntry): Promise<string> {
    const change = new LogAdRuleChange();
    change.moduleId = entry.moduleId;
    change.domain = entry.domain;
    change.added = true;
    return await RouteLogAdRules.undo(change);
  }

  static async add(moduleId: string, domain: string, enable: boolean): Promise<LogAdRuleResult> {
    const result = new LogAdRuleResult();
    const host = FeatureModules.normalizeDomain(domain);
    if (host.length === 0) { result.message = '此条日志没有可拦截的域名。'; return result; }
    if (FeatureModules.protectsPlayback(host)) {
      result.message = '此域名用于播放或业务校验，已受去广告模块保护。';
      return result;
    }
    const change = new LogAdRuleChange();
    change.moduleId = moduleId;
    change.domain = host;
    let ruleMode = false;
    let active = false;
    let title = '';
    await SettingsService.patchSettings((settings: AppSettings): boolean => {
      const module = FeatureModules.list(settings.featureModules).find((item: FeatureModule): boolean =>
        item.id === moduleId);
      if (module === undefined) { result.message = '这个模块已被删除，请重新选择。'; return false; }
      const allowed = settings.forceDirectSites.concat(settings.forceProxySites);
      if (allowed.some((site: string): boolean => FeatureModules.matchesSuffix(host, SiteRoutingPolicy.normalize(site)))) {
        result.message = '此域名被网站分流设为直连或代理。请先检查网站分流规则。';
        return false;
      }
      const before = settings.featureModules[moduleId] ?? new FeatureModuleSetting();
      const after = before;
      const domains = FeatureModules.normalizedDomains(before.domains);
      change.added = !FeatureModules.effectiveRules(module, before).some((rule: FeatureModulePresetRule): boolean =>
        FeatureModules.ruleMatches(rule, host));
      change.enabledByAction = enable && !before.enabled;
      if (!change.added && !change.enabledByAction) {
        result.message = `「${module.title}」已有这条规则。`;
        return false;
      }
      const nextDomains = change.added ? domains.concat(host) : domains;
      if (nextDomains.length > FeatureModuleSetting.MAX_DOMAINS) {
        result.message = '此模块的采集域名已满，请先移除一条。';
        return false;
      }
      after.domains = nextDomains;
      after.enabled = before.enabled || enable;
      after.updatedAt = Date.now();
      title = module.title;
      active = after.enabled;
      ruleMode = settings.proxyMode !== 'global' && settings.proxyMode !== 'direct';
      change.writtenDomains = after.domains.slice();
      settings.featureModules[moduleId] = after;
      return true;
    });
    if (result.message.length > 0) { return result; }
    result.change = change;
    const label = change.added ? `已加入「${title}」。` : `已开启「${title}」。`;
    result.message = label + await RouteLogAdRules.apply(active);
    if (active && !ruleMode) { result.message += ' 切换到智能规则模式后拦截。'; }
    return result;
  }

  static async undo(change: LogAdRuleChange): Promise<string> {
    let changed = false;
    let runtimeChanged = false;
    let stillCovered = false;
    await SettingsService.patchSettings((settings: AppSettings): boolean => {
      const module = settings.featureModules[change.moduleId];
      if (module === undefined) { return false; }
      const canDisable = change.enabledByAction && module.enabled &&
        module.domains.join('\n') === change.writtenDomains.join('\n');
      const canRemove = change.added && module.domains.includes(change.domain);
      if (!canDisable && !canRemove) { return false; }
      runtimeChanged = module.enabled;
      if (canRemove) {
        module.domains = module.domains.filter((domain: string): boolean => domain !== change.domain);
      }
      const definition = FeatureModules.list(settings.featureModules).find((candidate: FeatureModule): boolean =>
        candidate.id === change.moduleId);
      if (canDisable || (definition !== undefined && definition.generated
        && FeatureModules.effectiveRules(definition, module).length === 0)) {
        module.enabled = false;
      }
      stillCovered = RouteLogAdRules.remainingCoverage(settings, change.domain).length > 0;
      changed = true;
      return true;
    });
    if (!changed) { return '这条改动已经移除。'; }
    const message = '已撤销。' + await RouteLogAdRules.apply(runtimeChanged);
    return stillCovered ? message + ' 此域名仍被已启用模块的其他规则覆盖。' : message;
  }

  private static async apply(runtimeChanged: boolean): Promise<string> {
    const result = await RouteLogAdRules.applyState(runtimeChanged);
    return result.pending ? '保存或应用未确认，请到功能模块检查。' : result.message;
  }

  private static async applyState(runtimeChanged: boolean): Promise<LogAdApplyState> {
    const result = new LogAdApplyState();
    const saved = await FeatureRuleApply.save(runtimeChanged, 'log-ad-domain');
    result.pending = saved.pending;
    result.message = runtimeChanged || result.pending ? saved.message : '';
    return result;
  }
}

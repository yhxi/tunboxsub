import { http } from '@kit.NetworkKit';
import { AppSettings } from '../models/AppSettings';
import { AppProxyRoute } from './AppProxyRoute';
import { ConnectionOrchestrator } from './ConnectionOrchestrator';
import { ClashApiService } from './ClashApiService';
import { CoreLogLine, CoreLogStream } from './CoreLogStream';
import { FeatureModule, FeatureModules } from './FeatureModules';
import { RouteLogAdRules } from './RouteLogAdRules';
import { RouteLogRecord, parseRouteLog } from './RouteLogRecord';
import { SettingsService } from './SettingsService';
import { SiteRoutingPolicy } from './SiteRoutingPolicy';
import { SubscriptionDomainRuleStore } from './SubscriptionDomainRuleStore';

class RuleData {
  type: string = '';
  payload: string = '';
  proxy: string = '';
  extra: RuleExtra | null = null;
}

class RuleExtra {
  disabled: boolean = false;
}

class ActiveRules {
  rules: RuleData[] = [];
}

export class ActiveRuleInspector {
  private static async selectedExit(api: ClashApiService, target: string): Promise<string> {
    const seen = new Set<string>();
    let candidate = target;
    for (let i = 0; i < 8 && !seen.has(candidate); i++) {
      seen.add(candidate);
      const selection = await api.groupSelection(candidate);
      if (!selection || selection === candidate) { break; }
      candidate = selection;
    }
    return candidate;
  }

  private static source(settings: AppSettings, profileId: string, rule: RuleData): string {
    const type = rule.type.toLowerCase().replace(/[^a-z]/g, '');
    const payload = rule.payload.toLowerCase();
    if (type === 'ruleset') { return '规则集 ' + rule.payload; }
    if (type === 'domain' || type === 'domainsuffix') {
      const suffix = type === 'domainsuffix';
      const prefix = suffix ? 'DOMAIN-SUFFIX,' : 'DOMAIN,';
      const line = prefix + payload + ',' + rule.proxy;
      if (SubscriptionDomainRuleStore.load(profileId).some(item => item.line() === line)) { return '订阅自定义域名'; }
      if (suffix && ((rule.proxy === 'DIRECT' && settings.forceDirectSites.includes(payload))
        || (rule.proxy.startsWith('REJECT') && settings.forceBlockSites.includes(payload))
        || (rule.proxy !== 'DIRECT' && !rule.proxy.startsWith('REJECT') && settings.forceProxySites.includes(payload)))) {
        return '网站分流';
      }
      const module = RouteLogAdRules.locate(settings, payload, rule.type + '(' + payload + ')');
      if (module !== null && rule.proxy.startsWith('REJECT')) {
        const items = FeatureModules.list(settings.featureModules);
        return '功能模块 · ' + (items.find((item: FeatureModule): boolean => item.id === module.moduleId)?.title ?? module.moduleId);
      }
      if (settings.customRules.some((item: string): boolean => item.trim() === line)) { return '全局自定义规则'; }
    }
    return '当前生效配置';
  }

  static async observed(row: RouteLogRecord): Promise<string> {
    const settings = await SettingsService.load();
    const destination = row.destination.replace(/:\d+$/, '');
    const origin = RouteLogAdRules.locate(settings, destination, row.rule);
    const provider = /^RuleSet\(([^)]+)\)/i.exec(row.rule);
    const source = origin !== null ? '功能模块 · ' + (origin.title || origin.moduleId)
      : provider !== null ? '规则集 · ' + provider[1] : '实时路由日志';
    return '实测记录 · ' + new Date(row.receivedAt).toLocaleTimeString() + '\n'
      + '命中规则 · ' + (row.rule || '无单独规则') + '\n来源 · ' + source + '\n'
      + (row.failed ? '连接失败 · ' : '连接去向 · ') + (row.route || '未记录');
  }

  /** A separate observer sees only this explicit HTTPS attempt. It does not alter log recording. */
  static async probe(input: string, orchestrator: ConnectionOrchestrator): Promise<string> {
    const host = SiteRoutingPolicy.normalize(input);
    const error = SiteRoutingPolicy.domainError(host);
    if (error.length > 0) { return error; }
    const before = await SettingsService.loadSnapshot();
    const config = orchestrator.kernelConfigSeq();
    const api = await orchestrator.activeTunnelLatencyApi(before);
    const port = AppProxyRoute.activePort();
    const revision = AppProxyRoute.revision();
    const proxy = AppProxyRoute.requestProxy();
    if (api === null || port <= 0 || proxy === false) { return '连接 VPN 后才能通过隧道探测。'; }
    let finish: (row: RouteLogRecord | null) => void = (_row: RouteLogRecord | null): void => {};
    let start = 0;
    let timer = -1;
    const stream = new CoreLogStream((line: CoreLogLine): void => {
      if (start === 0 || line.receivedAt < start) { return; }
      const row = parseRouteLog(line.text, line.receivedAt);
      if (row !== null && row.network === 'TCP' && row.destination.toLowerCase() === host + ':443'
        && row.source.startsWith('127.0.0.1:')) { finish(row); }
    });
    const request = http.createHttp();
    try {
      const ready = await new Promise<boolean>((resolve): void => {
        const listen = (_lines: CoreLogLine[]): void => {
          const phase = stream.phase();
          if (phase === 'open') { done(true); }
          if (phase === 'closed') { done(false); }
        };
        const done = (ok: boolean): void => {
          clearTimeout(timer);
          stream.removeListener(listen);
          resolve(ok);
        };
        timer = setTimeout((): void => { done(false); }, 2000);
        stream.addListener(listen);
        stream.connect(api.currentPort(), api.currentSecret(), 'info');
      });
      if (!ready || revision !== AppProxyRoute.revision()) { return '当前隧道日志通道未就绪，请重试。'; }
      const row = await new Promise<RouteLogRecord | null>((resolve): void => {
        finish = resolve;
        timer = setTimeout((): void => { finish(null); }, 6500);
        start = Date.now();
        request.request('https://' + host + '/', {
          method: http.RequestMethod.HEAD, usingProxy: proxy, usingCache: false, connectTimeout: 4500, readTimeout: 5500
        }).catch((): void => { /* The core may still report the failed route. */ });
      });
      const after = await SettingsService.loadSnapshot();
      if (after.sessionGeneration !== before.sessionGeneration || after.phase !== 'connected'
        || revision !== AppProxyRoute.revision() || config !== orchestrator.kernelConfigSeq()) {
        return '连接已变化，请重新探测。';
      }
      return row === null ? '未收到该域名的路由记录。可能在 DNS 阶段拦截或当前线路不可用。'
        : ActiveRuleInspector.observed(row);
    } finally {
      clearTimeout(timer);
      request.destroy();
      stream.close();
    }
  }

  static async inspect(input: string, orchestrator: ConnectionOrchestrator): Promise<string> {
    const host = SiteRoutingPolicy.normalize(input);
    const error = SiteRoutingPolicy.domainError(host);
    if (error.length > 0) { return error; }
    const snapshot = await SettingsService.loadSnapshot();
    const config = orchestrator.kernelConfigSeq();
    const api = await orchestrator.activeTunnelLatencyApi(snapshot);
    if (api === null) { return '连接 VPN 后可检查当前生效规则。'; }
    const settings = await SettingsService.load();
    const mode = orchestrator.currentProxyMode(settings.proxyMode);
    const profileId = orchestrator.appliedProfile();
    let result = '';
    if (mode === 'direct' || mode === 'global') {
      const target = mode === 'direct' ? 'DIRECT' : 'GLOBAL';
      result = '来源 · 当前代理模式\n当前出口 · ' + await ActiveRuleInspector.selectedExit(api, target);
    } else {
      const json = await api.activeRulesJson();
      if (json === null) { return '当前隧道未返回规则列表，请重试。'; }
      const active = JSON.parse(json) as ActiveRules;
      if (!Array.isArray(active.rules)) { return '当前隧道未返回规则列表，请重试。'; }
      let unresolved = '';
      for (const rule of active.rules) {
        if (rule.extra?.disabled === true) { continue; }
        const type = rule.type.toLowerCase().replace(/[^a-z]/g, '');
        const value = rule.payload.toLowerCase();
        let matches = false;
        switch (type) {
          case 'domain': matches = host === value; break;
          case 'domainsuffix': matches = host === value || host.endsWith('.' + value); break;
          case 'domainkeyword': matches = host.includes(value); break;
          case 'match': matches = true; break;
          default:
            if (unresolved.length === 0) { unresolved = rule.type + ' ' + rule.payload; }
        }
        if (!matches) { continue; }
        const ruleText = rule.type + (rule.payload.length > 0 ? ' ' + rule.payload : '');
        const exit = await ActiveRuleInspector.selectedExit(api, rule.proxy);
        const path = exit === rule.proxy ? exit : rule.proxy + ' → ' + exit;
        result = (unresolved.length > 0 ? '候选规则 · ' : '命中规则 · ') + ruleText
          + '\n来源 · ' + ActiveRuleInspector.source(settings, profileId, rule)
          + '\n' + (unresolved.length > 0 ? '候选去向 · ' : '当前去向 · ') + path
          + (unresolved.length > 0 ? '\n在它之前还有条件 ' + unresolved + '。访问该域名后，可在实时日志查看实际命中。' : '');
        break;
      }
      if (result.length === 0) { result = '暂无可判定的域名规则。请查看该域名的实时日志。'; }
    }
    const after = await SettingsService.loadSnapshot();
    if (after.sessionGeneration !== snapshot.sessionGeneration || after.phase !== 'connected'
      || orchestrator.appliedProfile() !== profileId || orchestrator.currentProxyMode(settings.proxyMode) !== mode
      || config !== orchestrator.kernelConfigSeq()) {
      return '连接已变化，请重新检查。';
    }
    return result;
  }
}

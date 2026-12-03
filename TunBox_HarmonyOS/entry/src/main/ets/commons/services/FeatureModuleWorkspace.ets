import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { AppSettings, FeatureModulePresetRule, FeatureModuleSetting } from '../models/AppSettings';
import { FeatureModule, FeatureModules } from './FeatureModules';
import { GitHubAdRuleImport } from './GitHubAdRuleImport';
import { SiteRoutingPolicy } from './SiteRoutingPolicy';

const PACKAGE_FORMAT = 'tunboxsub-feature-module';
const MAX_FILE_BYTES = 256 * 1024;

export class ModuleImportParams {
  mode: string = 'github';
  moduleId: string = '';
  title: string = '';
  text: string = '';
  sourceUrl: string = '';
}

export class ModuleDraft {
  title: string = '';
  details: FeatureModuleSetting = new FeatureModuleSetting();
  rules: FeatureModulePresetRule[] = [];
  domains: string[] = [];
  skipped: number = 0;
  duplicates: number = 0;
  unsupportedRules: number = 0;
  unsupported: string = '';
  author: string = '';
}

class ModulePackage {
  format: string = PACKAGE_FORMAT;
  version: number = 1;
  title: string = '';
  description: string = '';
  moduleVersion: string = '';
  sourceUrl: string = '';
  sourceRuleKeys: string[] | null = null;
  rules: FeatureModulePresetRule[] = [];
  domains: string[] = [];
}

export class ModuleUpdate {
  id: string = '';
  title: string = '';
  base: string = '';
  state: string = '';
  message: string = '';
  changes: string[] = [];
  rules: FeatureModulePresetRule[] = [];
  sourceRuleKeys: string[] = [];
}

export class ModuleDomainMatch {
  id: string = '';
  title: string = '';
  detail: string = '';
  active: boolean = false;
}

export class ModuleDiagnosis {
  domain: string = '';
  summary: string = '';
  matches: ModuleDomainMatch[] = [];
}

export class FeatureModuleWorkspace {
  static key(rule: FeatureModulePresetRule): string { return rule.domain + '|' + rule.suffix; }

  static ruleLine(rule: FeatureModulePresetRule): string {
    return (rule.suffix ? 'DOMAIN-SUFFIX,' : 'DOMAIN,') + rule.domain + ',REJECT';
  }

  private static validateCount(rules: FeatureModulePresetRule[]): void {
    if (rules.length > FeatureModuleSetting.MAX_PRESET_RULES) {
      throw new Error('单个模块最多支持 ' + FeatureModuleSetting.MAX_PRESET_RULES + ' 条规则。');
    }
  }

  static compatibility(draft: ModuleDraft): string {
    const usable = draft.rules.filter((rule: FeatureModulePresetRule): boolean =>
      !FeatureModules.protectsRule(rule.domain, rule.suffix)).length;
    if (usable === 0) { return '没有可启用的域名规则'; }
    const partial = draft.unsupported.length > 0 || draft.unsupportedRules > 0 || usable < draft.rules.length;
    return (partial ? '部分兼容' : '域名规则兼容') + ' · 可用 ' + usable + ' 条';
  }

  static github(text: string, allowPreviewOnly: boolean = false): ModuleDraft {
    const result = GitHubAdRuleImport.parse(text, []);
    const unsupported = result.plugin.describe();
    if (result.additions.length === 0 && !(allowPreviewOnly && unsupported.length > 0)) {
      throw new Error('源文件没有可导入的域名拦截规则。');
    }
    FeatureModuleWorkspace.validateCount(result.additions);
    const draft = new ModuleDraft();
    draft.title = result.plugin.title.slice(0, FeatureModuleSetting.MAX_TITLE);
    draft.author = result.plugin.author;
    draft.unsupported = unsupported;
    draft.details.origin = 'github';
    draft.details.description = result.plugin.description;
    draft.details.version = result.plugin.version;
    draft.details.sourceRuleKeys = result.additions.map((rule: FeatureModulePresetRule): string =>
      FeatureModuleWorkspace.key(rule));
    draft.rules = FeatureModules.setPresetsEnabled(result.additions, true);
    draft.duplicates = result.duplicates;
    draft.unsupportedRules = result.skipped;
    draft.skipped = result.skipped + result.duplicates;
    return draft;
  }

  static local(text: string, origin: string): ModuleDraft {
    if (util.TextEncoder.create('utf-8').encodeInto(text).byteLength > MAX_FILE_BYTES) {
      throw new Error('模块文件超过 256 KB。');
    }
    const body = text.trim().replace(/^\uFEFF/, '');
    if (body.startsWith('{')) { return FeatureModuleWorkspace.unpack(body); }
    const draft = new ModuleDraft();
    draft.details.origin = origin;
    const normalized: string[] = [];
    for (const raw of body.split(/\r?\n/)) {
      const line = raw.trim();
      if (line.length === 0 || (line.startsWith('#') && !line.startsWith('#!')) || line.startsWith('//')) { continue; }
      const suffix = line.startsWith('*.');
      const domain = FeatureModules.normalizeDomain(suffix ? line.slice(2) : line);
      if (domain.length > 0) { normalized.push((suffix ? 'DOMAIN-SUFFIX,' : 'DOMAIN,') + domain + ',REJECT'); }
      else { normalized.push(line); }
    }
    const result = GitHubAdRuleImport.parse(normalized.join('\n'), []);
    draft.title = result.plugin.title.slice(0, FeatureModuleSetting.MAX_TITLE);
    draft.author = result.plugin.author;
    draft.unsupported = result.plugin.describe();
    draft.details.description = result.plugin.description;
    draft.details.version = result.plugin.version;
    for (const item of result.additions) {
      draft.rules.push(new FeatureModulePresetRule(item.domain, item.suffix, FeatureModules.canEnablePreset(item)));
    }
    FeatureModuleWorkspace.validateCount(draft.rules);
    if (draft.rules.length === 0 && draft.unsupported.length === 0) {
      throw new Error('没有找到可用域名。每行填写一个域名、*.域名或域名拦截规则。');
    }
    draft.duplicates = result.duplicates;
    draft.unsupportedRules = result.skipped;
    draft.skipped = result.skipped + result.duplicates;
    return draft;
  }

  private static unpack(text: string): ModuleDraft {
    const value = JSON.parse(text) as ModulePackage;
    if (value === null || value.format !== PACKAGE_FORMAT || value.version !== 1 ||
      !Array.isArray(value.rules) || !Array.isArray(value.domains)) {
      throw new Error('请选择 TunboxSub 导出的模块 JSON 文件。');
    }
    FeatureModuleWorkspace.validateCount(value.rules);
    if (value.domains.length > FeatureModuleSetting.MAX_DOMAINS) { throw new Error('模块的自定义域名数量超限。'); }
    const draft = new ModuleDraft();
    draft.title = typeof value.title === 'string' ? value.title.slice(0, FeatureModuleSetting.MAX_TITLE) : '';
    draft.details.description = typeof value.description === 'string' ? value.description.slice(0, FeatureModuleSetting.MAX_DESCRIPTION) : '';
    draft.details.version = typeof value.moduleVersion === 'string' ? value.moduleVersion.slice(0, FeatureModuleSetting.MAX_VERSION) : '';
    draft.details.sourceUrl = typeof value.sourceUrl === 'string' ? GitHubAdRuleImport.rawUrl(value.sourceUrl) : '';
    draft.details.origin = draft.details.sourceUrl.length > 0 ? 'github' : 'file';
    const keys = new Set<string>();
    for (const entry of value.rules) {
      const domain = entry && typeof entry.domain === 'string' ? FeatureModules.normalizeDomain(entry.domain) : '';
      if (!entry || domain.length === 0 || typeof entry.suffix !== 'boolean' || typeof entry.enabled !== 'boolean') {
        draft.skipped++;
        continue;
      }
      const key = domain + '|' + entry.suffix;
      if (keys.has(key)) { draft.skipped++; continue; }
      keys.add(key);
      draft.rules.push(new FeatureModulePresetRule(domain, entry.suffix,
        entry.enabled && !FeatureModules.protectsRule(domain, entry.suffix)));
    }
    const domains = value.domains.filter((domain: string): boolean => typeof domain === 'string');
    draft.domains = FeatureModules.normalizedDomains(domains).filter((host: string): boolean => !FeatureModules.protectsPlayback(host));
    draft.skipped += value.domains.length - draft.domains.length;
    if (draft.details.sourceUrl.length > 0 && Array.isArray(value.sourceRuleKeys)) {
      draft.details.sourceRuleKeys = value.sourceRuleKeys.slice(0, FeatureModuleSetting.MAX_PRESET_RULES)
        .filter((key: string): boolean => typeof key === 'string' && key.length <= 260 &&
          (key.endsWith('|true') || key.endsWith('|false')));
    }
    if (draft.rules.length + draft.domains.length === 0) { throw new Error('文件里没有可保存的模块规则。'); }
    return draft;
  }

  static pack(title: string, details: FeatureModuleSetting, rules: FeatureModulePresetRule[], domains: string[]): string {
    const record = new ModulePackage();
    record.title = title;
    record.description = details.description;
    record.moduleVersion = details.version;
    record.sourceUrl = GitHubAdRuleImport.rawUrl(details.sourceUrl);
    record.sourceRuleKeys = record.sourceUrl.length > 0 ? details.sourceRuleKeys : null;
    record.rules = rules;
    record.domains = domains;
    return JSON.stringify(record);
  }

  static async selectFile(context: Context): Promise<ModuleDraft | null> {
    const dialog = new picker.DocumentViewPicker(context);
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['.json', '.txt', '.list', '.yaml', '.yml', '.conf', '.sgmodule'];
    const uris = await dialog.select(options);
    if (uris.length === 0) { return null; }
    const file = await fs.open(uris[0], fs.OpenMode.READ_ONLY);
    try {
      const size = (await fs.stat(file.fd)).size;
      if (size === 0 || size > MAX_FILE_BYTES) { throw new Error('请选择 256 KB 以内的模块文件。'); }
      const bytes = new ArrayBuffer(size);
      const chunk = new ArrayBuffer(Math.min(16384, size));
      let offset = 0;
      while (offset < size) {
        const read = await fs.read(file.fd, chunk, { length: Math.min(chunk.byteLength, size - offset) });
        if (read <= 0) { throw new Error('模块文件读取不完整。'); }
        new Uint8Array(bytes).set(new Uint8Array(chunk, 0, read), offset);
        offset += read;
      }
      const text = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(bytes));
      const draft = FeatureModuleWorkspace.local(text, 'file');
      if (draft.title.length === 0) {
        const uri = uris[0].split('?')[0];
        const name = uri.substring(uri.lastIndexOf('/') + 1);
        let label = name;
        try { label = decodeURIComponent(name); } catch (_error) {}
        draft.title = label.replace(/\.[^.]+$/, '').slice(0, FeatureModuleSetting.MAX_TITLE) || '本地模块';
      }
      return draft;
    } finally { await fs.close(file); }
  }

  static async saveFile(context: Context, title: string, text: string): Promise<boolean> {
    const fileName = title.replace(/[\\/:*?"<>|\r\n]/g, '_').trim() || 'TunboxSub-module';
    const dialog = new picker.DocumentViewPicker(context);
    const opts = new picker.DocumentSaveOptions();
    opts.newFileNames = [fileName + '.tunbox-module.json'];
    opts.fileSuffixChoices = ['TunboxSub 模块|.json'];
    const uris = await dialog.save(opts);
    if (uris.length === 0) { return false; }
    const buffer = util.TextEncoder.create('utf-8').encodeInto(text);
    const file = await fs.open(uris[0], fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try {
      if (await fs.write(file.fd, buffer.buffer) !== buffer.byteLength) { throw new Error('模块文件写入不完整。'); }
    } finally { await fs.close(file); }
    return true;
  }

  static diff(module: FeatureModule, state: FeatureModuleSetting, latest: FeatureModulePresetRule[]): ModuleUpdate {
    const result = new ModuleUpdate();
    result.id = module.id;
    result.title = module.title;
    result.base = JSON.stringify(state);
    result.sourceRuleKeys = latest.map((rule: FeatureModulePresetRule): string => FeatureModuleWorkspace.key(rule));
    const sourceKeys = new Set(result.sourceRuleKeys);
    const existing = FeatureModules.presetRules(module, state.presetRules);
    const previous = new Map<string, FeatureModulePresetRule>();
    for (const rule of existing) { previous.set(FeatureModuleWorkspace.key(rule), rule); }
    const oldSource = new Set(state.sourceRuleKeys ?? []);
    for (const rule of latest) {
      const saved = previous.get(FeatureModuleWorkspace.key(rule));
      if (saved === undefined) { result.changes.push('新增 · ' + (rule.suffix ? '*.' : '') + rule.domain); }
      result.rules.push(new FeatureModulePresetRule(rule.domain, rule.suffix,
        saved?.enabled === true && FeatureModules.canEnablePreset(rule)));
    }
    for (const rule of existing) {
      const key = FeatureModuleWorkspace.key(rule);
      if (sourceKeys.has(key)) { continue; }
      if (oldSource.has(key)) { result.changes.push('移除 · ' + (rule.suffix ? '*.' : '') + rule.domain); }
      else { result.rules.push(rule); }
    }
    FeatureModuleWorkspace.validateCount(result.rules);
    result.state = result.changes.length > 0 || state.sourceRuleKeys === null ? 'review' : 'current';
    result.message = result.changes.length > 0 ? result.changes.length + ' 项变化'
      : state.sourceRuleKeys === null ? '可建立来源基线，保留本地条目' : '已是最新';
    return result;
  }

  static diagnose(domainInput: string, settings: AppSettings): ModuleDiagnosis {
    const result = new ModuleDiagnosis();
    const domain = FeatureModules.normalizeDomain(domainInput);
    result.domain = domain;
    if (domain.length === 0) { result.summary = '请输入完整域名，例如 ads.example.com。'; return result; }
    const allowed = settings.forceDirectSites.concat(settings.forceProxySites).map(SiteRoutingPolicy.normalize);
    const exception = allowed.find((site: string): boolean => FeatureModules.matchesSuffix(domain, site));
    const blocked = settings.forceBlockSites.map(SiteRoutingPolicy.normalize)
      .find((site: string): boolean => FeatureModules.matchesSuffix(domain, site));
    const ruleMode = settings.proxyMode !== 'direct' && settings.proxyMode !== 'global';
    for (const module of FeatureModules.list(settings.featureModules)) {
      const state = settings.featureModules[module.id] ?? new FeatureModuleSetting();
      const local = state.domains.map((host: string): FeatureModulePresetRule => new FeatureModulePresetRule(host, false, true));
      for (const rule of FeatureModules.presetRules(module, state.presetRules).concat(local)) {
        if (!FeatureModules.ruleMatches(rule, domain)) { continue; }
        const match = new ModuleDomainMatch();
        match.id = module.id;
        match.title = module.title;
        let reason = '计划拦截';
        if (FeatureModules.protectsRule(rule.domain, rule.suffix)) { reason = '播放保护'; }
        else if (exception !== undefined) { reason = '网站分流放行'; }
        else if (!state.enabled) { reason = '模块关闭'; }
        else if (!rule.enabled) { reason = '规则关闭'; }
        else if (!ruleMode) { reason = '当前模式未使用规则'; }
        else { match.active = true; }
        match.detail = (rule.suffix ? '*.' : '') + rule.domain + ' · ' + reason;
        result.matches.push(match);
      }
    }
    const active = result.matches.filter((match: ModuleDomainMatch): boolean => match.active).length;
    result.summary = blocked !== undefined ? '网站分流对 ' + blocked + ' 另有拦截规则。'
      : exception !== undefined ? '网站分流已为 ' + exception + ' 设置直连或代理，模块规则会让过。'
      : active > 1 ? '有 ' + active + ' 条启用规则同时覆盖这个域名。'
        : active === 1 ? '有 1 条启用规则覆盖这个域名。'
          : result.matches.length > 0 ? '命中了配置中的规则，当前没有模块拦截。' : '当前模块没有匹配这个域名。';
    return result;
  }
}

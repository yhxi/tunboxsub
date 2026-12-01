import { http } from '@kit.NetworkKit';
import { FeatureModulePresetRule } from '../models/AppSettings';
import { AppProxyRoute } from './AppProxyRoute';
import { FeatureModules } from './FeatureModules';

export class AdRuleImportDraft {
  additions: FeatureModulePresetRule[] = [];
  duplicates: number = 0;
  skipped: number = 0;
  protectedCount: number = 0;
}

export class GitHubAdRuleImport {
  private static readonly MAX_BYTES: number = 128 * 1024;

  static rawUrl(input: string): string {
    const match = /^https:\/\/(github\.com|raw\.githubusercontent\.com)\/([^?#\s]+)(?:[?#][^\s]*)?$/i.exec(input.trim());
    if (match === null) { return ''; }
    const parts = match[2].split('/');
    if (match[1].toLowerCase() === 'github.com') {
      if (parts.length < 5 || (parts[2] !== 'blob' && parts[2] !== 'raw')) { return ''; }
      parts.splice(2, 1);
    }
    if (parts.length < 4 || !/^[a-z0-9_.-]+$/i.test(parts[0]) || !/^[a-z0-9_.-]+$/i.test(parts[1])) {
      return '';
    }
    const encoded: string[] = [];
    try {
      for (const part of parts) {
        const decoded = decodeURIComponent(part);
        if (decoded.length === 0 || decoded === '.' || decoded === '..' || /[\\/\x00-\x1f\x7f]/.test(decoded)) {
          return '';
        }
        encoded.push(encodeURIComponent(decoded));
      }
    } catch (_error) {
      return '';
    }
    return 'https://raw.githubusercontent.com/' + encoded.join('/');
  }

  static parse(text: string, existing: FeatureModulePresetRule[]): AdRuleImportDraft {
    const result = new AdRuleImportDraft();
    const known = new Set<string>();
    for (const rule of existing) {
      known.add(FeatureModules.normalizeDomain(rule.domain) + '|' + rule.suffix);
    }
    let ruleSection = true;
    for (const source of text.split(/\r?\n/)) {
      let line = source.trim();
      if (line.length === 0 || line.startsWith('#') || line.startsWith('//')) { continue; }
      const section = /^\[([a-z0-9_-]+)\]$/i.exec(line);
      if (section !== null) {
        const name = section[1].toLowerCase();
        ruleSection = name === 'rule' || name === 'rules' || name === 'filter_local';
        continue;
      }
      if (!ruleSection || line.toLowerCase() === 'rules:') { continue; }
      line = line.replace(/\s+(?:#|\/\/).*$/, '').replace(/^-\s+/, '').trim();
      if ((line.startsWith('"') && line.endsWith('"')) || (line.startsWith("'") && line.endsWith("'"))) {
        line = line.slice(1, -1);
      }
      const fields = line.split(',').map((field: string): string => field.trim());
      const kind = fields[0].toUpperCase();
      const suffix = kind === 'HOST-SUFFIX' || kind === 'DOMAIN-SUFFIX';
      if (fields.length !== 3 || (!suffix && kind !== 'HOST' && kind !== 'DOMAIN')
        || fields[2].toUpperCase() !== 'REJECT') {
        result.skipped++;
        continue;
      }
      const host = FeatureModules.normalizeDomain(fields[1]);
      if (host.length === 0) { result.skipped++; continue; }
      const key = host + '|' + suffix;
      if (known.has(key)) { result.duplicates++; continue; }
      known.add(key);
      if (FeatureModules.protectsRule(host, suffix)) { result.protectedCount++; }
      result.additions.push(new FeatureModulePresetRule(host, suffix, false));
    }
    return result;
  }

  static async download(input: string): Promise<string> {
    const raw = GitHubAdRuleImport.rawUrl(input);
    if (raw.length === 0) { throw new Error('请填写 GitHub 文件页或 Raw 链接。'); }
    const request = http.createHttp();
    try {
      const response = await request.request(raw, {
        method: http.RequestMethod.GET,
        header: { 'User-Agent': 'TunboxSub', 'Accept': 'text/plain' },
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 10000,
        readTimeout: 15000,
        maxLimit: GitHubAdRuleImport.MAX_BYTES,
        usingCache: false,
        usingProxy: AppProxyRoute.requestProxy()
      });
      if (response.responseCode !== 200 || typeof response.result !== 'string') {
        throw new Error('无法读取文件，请检查链接和仓库权限。');
      }
      return response.result;
    } finally {
      request.destroy();
    }
  }
}

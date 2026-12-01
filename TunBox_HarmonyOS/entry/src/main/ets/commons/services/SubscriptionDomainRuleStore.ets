import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { coreBridge } from '../../core/CoreBridge';
import { ProfileRepository } from '../tunbox/ProfileRepository';
import { privateFs } from './PrivateFileStore';
import { SubscriptionDomainRule } from './SubscriptionDomainRule';

const MAX_BYTES = 128 * 1024;

class SubscriptionConfigRulePreview {
  lines: string[] = [];
  hasInactive: boolean = false;
}

export class SubscriptionDomainRuleStore {
  static readonly MAX_RULES = 200;

  private static path(profileId: string): string {
    return ProfileRepository.pathOf(profileId) + '.domain-rules.json';
  }

  static load(profileId: string): SubscriptionDomainRule[] {
    if (profileId.length === 0) { return []; }
    const stored = privateFs.readCapped(SubscriptionDomainRuleStore.path(profileId), MAX_BYTES);
    if (!stored.ok || stored.truncated || stored.text.length === 0) { return []; }
    try {
      const raw = JSON.parse(stored.text) as SubscriptionDomainRule[];
      if (!Array.isArray(raw) || raw.length > SubscriptionDomainRuleStore.MAX_RULES) { return []; }
      const rules: SubscriptionDomainRule[] = [];
      for (const entry of raw) {
        if (entry === null || typeof entry.domain !== 'string' || typeof entry.suffix !== 'boolean'
          || typeof entry.target !== 'string') { continue; }
        const rule = new SubscriptionDomainRule(entry.domain, entry.suffix, entry.target);
        if (rule.valid() && !rules.some((existing: SubscriptionDomainRule): boolean => existing.key() === rule.key())) {
          rules.push(rule);
        }
      }
      return rules;
    } catch (_error) {
      return [];
    }
  }

  static save(profileId: string, rules: SubscriptionDomainRule[]): void {
    if (!ProfileRepository.exists(profileId)) { throw new Error('订阅配置不存在，请先刷新或导入'); }
    if (rules.length > SubscriptionDomainRuleStore.MAX_RULES) {
      throw new Error(`最多保存 ${SubscriptionDomainRuleStore.MAX_RULES} 条自定义规则`);
    }
    if (rules.some((rule: SubscriptionDomainRule): boolean => !rule.valid())) { throw new Error('规则格式无效'); }
    const body = JSON.stringify(rules);
    if (util.TextEncoder.create('utf-8').encodeInto(body).byteLength > MAX_BYTES) { throw new Error('规则总长度超限'); }
    const target = SubscriptionDomainRuleStore.path(profileId);
    const temporary = target + '.' + util.generateRandomUUID();
    try {
      privateFs.writePrivate(temporary, body);
      fs.renameSync(temporary, target);
    } finally {
      privateFs.remove(temporary);
    }
  }

  static remove(profileId: string): void {
    if (profileId.length > 0) { privateFs.remove(SubscriptionDomainRuleStore.path(profileId)); }
  }

  static async previewRules(profileId: string): Promise<string[]> {
    if (!ProfileRepository.exists(profileId)) { throw new Error('订阅配置不存在，请先刷新或导入'); }
    const base = await coreBridge.getProfileBase(ProfileRepository.pathOf(profileId));
    return SubscriptionDomainRuleStore.buildRulePreview(base.config, SubscriptionDomainRuleStore.load(profileId)).lines;
  }

  private static buildRulePreview(config: Record<string, Object>,
    saved: SubscriptionDomainRule[]): SubscriptionConfigRulePreview {
    const preview = new SubscriptionConfigRulePreview();
    const custom = SubscriptionDomainRule.activeLines(saved, SubscriptionDomainRule.nodeTargets(config));
    const original = config['rules'];
    preview.lines = custom.concat(Array.isArray(original) ? original as string[] : []);
    preview.hasInactive = custom.length !== saved.length;
    return preview;
  }

  static async exportYaml(profileId: string): Promise<string> {
    const source = ProfileRepository.read(profileId);
    if (source.trim().length === 0) { throw new Error('订阅配置不存在，请先刷新或导入'); }
    const rules = SubscriptionDomainRuleStore.load(profileId);
    if (rules.length === 0) { return source; }
    const base = await coreBridge.getProfileBase(ProfileRepository.pathOf(profileId));
    const preview = SubscriptionDomainRuleStore.buildRulePreview(base.config, rules);
    if (preview.hasInactive) {
      throw new Error('有规则指向已不存在的节点，请编辑规则后再导出');
    }
    base.config['rules'] = preview.lines;
    return await coreBridge.prepareProfile(JSON.stringify(base.config));
  }
}

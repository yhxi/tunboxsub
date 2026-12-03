import { ConnState, ConnectionOrchestrator } from './ConnectionOrchestrator';
import { SettingsService } from './SettingsService';

const STATUS_KEY = 'feature_rule_apply_status';

export class FeatureRuleApplyResult {
  message: string = '';
  persisted: boolean = false;
  pending: boolean = false;
}

/** Shared by the module list, rule editor and ad log for the current app session. */
export class FeatureRuleApply {
  private static revision: number = 0;
  private static appliedConfig: number = -1;

  static confirmed(config: number): boolean {
    return FeatureRuleApply.appliedConfig === config;
  }

  static async save(runtimeChanged: boolean, reason: string): Promise<FeatureRuleApplyResult> {
    const revision = runtimeChanged ? ++FeatureRuleApply.revision : FeatureRuleApply.revision;
    const result = new FeatureRuleApplyResult();
    try {
      if (runtimeChanged) { FeatureRuleApply.publish(revision, 'saving'); }
      await SettingsService.flushNow();
      result.persisted = true;
      if (!runtimeChanged) {
        result.message = '已保存。';
        return result;
      }
      const settings = await SettingsService.load();
      const orchestrator = ConnectionOrchestrator.instance();
      if (settings.proxyMode === 'global' || settings.proxyMode === 'direct'
        || orchestrator.state !== ConnState.CONNECTED) {
        FeatureRuleApply.publish(revision, 'saved');
        result.message = '已保存，连接并使用智能规则模式时应用。';
        return result;
      }
      FeatureRuleApply.publish(revision, 'applying');
      result.pending = !await orchestrator.reloadRulesHot(reason);
      if (!result.pending && revision === FeatureRuleApply.revision) {
        FeatureRuleApply.appliedConfig = orchestrator.kernelConfigSeq();
      }
      FeatureRuleApply.publish(revision, result.pending ? 'pending' : 'applied');
      result.message = result.pending ? '已保存，当前 VPN 应用未确认。' : '已应用到当前 VPN。';
    } catch (_error) {
      result.pending = true;
      if (runtimeChanged) { FeatureRuleApply.publish(revision, result.persisted ? 'pending' : 'unsaved'); }
      result.message = result.persisted ? '已保存，当前 VPN 应用未确认。' : '保存未确认，请重试。';
    }
    return result;
  }

  private static publish(revision: number, state: string): void {
    if (revision === FeatureRuleApply.revision) { AppStorage.setOrCreate(STATUS_KEY, state); }
  }
}

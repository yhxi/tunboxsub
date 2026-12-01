import { formBindingData, formProvider } from '@kit.FormKit';
import { AppSettings } from '../models/AppSettings';
import { FormLatencyResult, FormLatencyStatus } from '../models/FormLatencyResult';
import { effectiveTestUrl, LatencyProbeKind } from '../latency/LatencyProbe';
import { AppLogger } from '../utils/AppLogger';
import { ConnectionOrchestrator } from './ConnectionOrchestrator';
import { FormCardStyle } from './FormCardStyle';
import { FormStateCode, FormStateSync } from './FormStateSync';
import { SettingsService } from './SettingsService';

class FormLatencyBinding {
  readonly latencyPacket: string;

  constructor(latencyPacket: string) {
    this.latencyPacket = latencyPacket;
  }
}

export class FormCardLatency {
  private static testing: boolean = false;

  static async test(context: Context, formId: string, nodeName: string, stateCode: string): Promise<void> {
    if (FormCardLatency.testing || !FormCardStyle.validId(formId)
      || nodeName.length === 0 || nodeName === '自动选择' || nodeName === '未选择节点') {
      return;
    }
    if (stateCode !== FormStateCode.CONNECTED && stateCode !== FormStateCode.DISCONNECTED
      && stateCode !== FormStateCode.FAILED) {
      return;
    }
    FormCardLatency.testing = true;
    const result = new FormLatencyResult(nodeName, stateCode);
    const connected = stateCode === FormStateCode.CONNECTED;
    try {
      const info = await formProvider.getPublishedRunningFormInfoById(formId);
      if (FormCardStyle.read(context, formId, info.formName) !== 'slider') { return; }
      const before = await FormStateSync.calibrate(context);
      if (before.nodeName !== nodeName || before.stateCode !== stateCode) {
        await FormCardLatency.publish(formId, null);
        return;
      }
      result.proxyChainEntry = before.proxyChainEntry;
      await FormCardLatency.publish(formId, result);
      const settings = await SettingsService.load();
      const session = await SettingsService.loadSnapshot();
      const orchestrator = ConnectionOrchestrator.instance();
      const api = connected ? await orchestrator.activeTunnelLatencyApi(session) : await orchestrator.ensureLatencyApi();
      result.status = FormLatencyStatus.UNAVAILABLE;
      if (api !== null) {
        // A chain exit's kernel name includes its dialer route, so probing it measures both hops.
        const targetName = connected ? before.nodeName : nodeName;
        const probe = await api.testLatencyDetailed(targetName, effectiveTestUrl(settings),
          AppSettings.DEFAULT_DELAY_TEST_TIMEOUT);
        if (probe.delayMs > 0) {
          result.status = FormLatencyStatus.MEASURED;
          result.delayMs = probe.delayMs;
        } else if (probe.failKind === LatencyProbeKind.TIMEOUT) {
          result.status = FormLatencyStatus.TIMEOUT;
        }
      }
      const after = await FormStateSync.calibrate(context);
      const currentSettings = await SettingsService.load();
      const currentSession = await SettingsService.loadSnapshot();
      const sameSelection = currentSession.sessionGeneration === session.sessionGeneration
        && (connected ? currentSession.startedAt === session.startedAt
          : currentSettings.preferredNodeId === settings.preferredNodeId)
        && effectiveTestUrl(currentSettings) === effectiveTestUrl(settings);
      const sameCard = FormCardStyle.read(context, formId, info.formName) === 'slider';
      await FormCardLatency.publish(formId,
        sameCard && sameSelection && after.nodeName === nodeName && after.stateCode === stateCode
          && after.proxyChainEntry === before.proxyChainEntry ? result : null);
    } catch (error) {
      AppLogger.warn('FormCardLatency', `node latency unavailable: ${AppLogger.errText(error)}`);
      result.status = FormLatencyStatus.UNAVAILABLE;
      await FormCardLatency.publish(formId, result).catch((): void => {});
    } finally {
      FormCardLatency.testing = false;
    }
  }

  private static async publish(formId: string, result: FormLatencyResult | null): Promise<void> {
    const data = new FormLatencyBinding(result === null ? '' : JSON.stringify(result));
    await formProvider.updateForm(formId, formBindingData.createFormBindingData(data));
  }
}

import { RouteSwitch } from './RouteSwitch';
import { AppSettings, AutoSelectModes } from '../models/AppSettings';
import { ProxyNode } from '../models/ProxyNode';
import { ProfileRepository } from '../tunbox/ProfileRepository';
import { coreBridge } from '../../core/CoreBridge';
import { ConnState, ConnectionOrchestrator } from './ConnectionOrchestrator';
import { ProfileProxyChain, ProxyChainPreset } from './ProfileProxyChain';
import { ProfileProxyChainStore } from './ProfileProxyChainStore';
import { SettingsService } from './SettingsService';
import { SubscriptionService } from './SubscriptionService';
import { UiGuardian } from './UiGuardian';
import { effectiveTestUrl } from '../latency/LatencyProbe';
import { LatencyProbeKind, LatencyProbeResult } from '../latency/LatencyKinds';
import { IsolatedLatencyCore, IsolatedLatencyPorts } from './IsolatedLatencyCore';

export class ProxyChainActivation {
  static async compareLatency(context: Context, preset: ProxyChainPreset, profileId: string,
    orchestrator: ConnectionOrchestrator): Promise<string> {
    const settings = await SettingsService.load();
    const network = orchestrator.networkGeneration();
    // A disabled override also suppresses the profile's enabled chain for the single-node samples.
    const standalone = new ProfileProxyChain();
    const revisions = [profileId, preset.entrySource, preset.exitSource]
      .map((id: string): string => ProfileRepository.revisionOf(id));
    const entry = await ProxyChainActivation.isolatedSample(context, preset.entrySource, preset.entry,
      settings, orchestrator, standalone);
    const exit = await ProxyChainActivation.isolatedSample(context, preset.exitSource, preset.exit,
      settings, orchestrator, standalone);
    const chain = preset.forProfile(profileId);
    const complete = await ProxyChainActivation.isolatedSample(context, profileId, chain.kernelExit(),
      settings, orchestrator, chain);
    if (network !== orchestrator.networkGeneration()) { throw new Error('网络已变化，请重新测速'); }
    if ([profileId, preset.entrySource, preset.exitSource].some((id: string, index: number): boolean =>
      ProfileRepository.revisionOf(id) !== revisions[index])) {
      throw new Error('配置已变化，请重新测速');
    }
    return '入口单测 ' + entry + ' · 出口单测 ' + exit + ' · 完整链路 ' + complete;
  }

  private static async isolatedSample(context: Context, profileId: string, nodeName: string,
    settings: AppSettings, orchestrator: ConnectionOrchestrator, chain: ProfileProxyChain): Promise<string> {
    const api = await IsolatedLatencyCore.open(context, (ports: IsolatedLatencyPorts, secret: string): Promise<string> =>
      orchestrator.buildIsolatedLatencyYaml(profileId, settings, ports.apiPort, ports.mixedPort, ports.dnsPort, secret, chain));
    try {
      const result = await api.testLatencyDetailed(nodeName, effectiveTestUrl(settings), AppSettings.DEFAULT_DELAY_TEST_TIMEOUT);
      if (!IsolatedLatencyCore.networkCurrent()) { throw new Error('网络已变化，请重新测速'); }
      return ProxyChainActivation.latencyLabel(result);
    } finally {
      await IsolatedLatencyCore.close();
    }
  }

  static async enable(preset: ProxyChainPreset, profileId: string, subscriptions: SubscriptionService,
    orchestrator: ConnectionOrchestrator): Promise<void> {
    if (!ProfileRepository.exists(profileId) || ProfileRepository.currentId() !== profileId) {
      throw new Error('请先选择可用的订阅配置');
    }
    if (orchestrator.activeProxyChainKey() === preset.key()) { return; }
    const state = orchestrator.state;
    if (state !== ConnState.DISCONNECTED && state !== ConnState.ERROR && state !== ConnState.CONNECTED) {
      throw new Error('VPN 正在切换，请稍后重试');
    }
    const chain = preset.forProfile(profileId);
    const base = await coreBridge.getProfileBase(ProfileRepository.pathOf(profileId));
    await ProfileProxyChainStore.resolve(chain);
    const reason = chain.apply(base.config);
    if (reason.length > 0) { throw new Error(reason); }
    await RouteSwitch.run(preset.entry + ' → ' + preset.exit, profileId, subscriptions, orchestrator,
      async attempt => {
        if (ProfileRepository.currentId() !== profileId) { throw new Error('当前订阅已切换，请重试'); }
        ProfileProxyChainStore.save(profileId, chain);

        const exitName = chain.kernelExit();
        const node = subscriptions.nodesOf(profileId).find(candidate => candidate.name === exitName) ?? new ProxyNode();
        if (node.id.length === 0) {
          node.id = 'core:' + exitName;
          node.name = exitName;
          node.originalName = exitName;
          node.subscriptionId = profileId;
        }
        let modeOverride = '';
        await SettingsService.patchSettings((settings: AppSettings): void => {
          settings.autoSelectMode = AutoSelectModes.MANUAL;
          settings.preferredNodeId = node.id;
          settings.preferredNodeName = exitName;
          settings.preferredNodeSubscriptionId = profileId;
          settings.preferredNodeNamesBySubscription = AppSettings.rememberPreferredNodeName(
            settings.preferredNodeNamesBySubscription, profileId, exitName);
          if (orchestrator.currentProxyMode(settings.proxyMode) === 'direct') {
            settings.proxyMode = 'rule';
            modeOverride = 'rule';
          }
        });
        await SettingsService.flushNow();
        if (ProfileRepository.currentId() !== profileId) { throw new Error('当前订阅已切换，请重试'); }
        UiGuardian.clearExternalCancelSuppression();
        attempt.assertCurrent();
        const connected = attempt.connected
          ? await orchestrator.reconnectWithNode(node, subscriptions, 'proxy-chain-enabled', modeOverride)
          : await orchestrator.connect(node, subscriptions, modeOverride);
        if (!connected) { throw new Error(orchestrator.lastError || '链式代理连接失败'); }
        if (orchestrator.activeProxyChainKey() !== preset.key()) { throw new Error('VPN 已连接，所选链路未生效'); }
      });
  }

  static async testLatency(context: Context, preset: ProxyChainPreset, profileId: string,
    orchestrator: ConnectionOrchestrator): Promise<string> {
    const settings = await SettingsService.load();
    const chain = preset.forProfile(profileId);
    const key = preset.key();
    const testUrl = effectiveTestUrl(settings);
    const timeout = AppSettings.DEFAULT_DELAY_TEST_TIMEOUT;
    if (orchestrator.activeProxyChainKey() === key) {
      const snapshot = await SettingsService.loadSnapshot();
      const running = await orchestrator.activeTunnelLatencyApi(snapshot);
      if (running !== null && orchestrator.activeProxyChainKey() === key) {
        const result = await running.testLatencyDetailed(orchestrator.currentNodeName(), testUrl, timeout);
        const after = await SettingsService.loadSnapshot();
        if (after.sessionGeneration !== snapshot.sessionGeneration || orchestrator.activeProxyChainKey() !== key) {
          throw new Error('链路已切换，请重新测速');
        }
        return ProxyChainActivation.latencyLabel(result);
      }
    }
    const api = await IsolatedLatencyCore.open(context, (ports: IsolatedLatencyPorts, secret: string): Promise<string> =>
      orchestrator.buildIsolatedLatencyYaml(profileId, settings, ports.apiPort, ports.mixedPort, ports.dnsPort, secret, chain));
    try {
      const result = await api.testLatencyDetailed(chain.kernelExit(), testUrl, timeout);
      if (!IsolatedLatencyCore.networkCurrent()) { throw new Error('网络已变化，请重新测速'); }
      return ProxyChainActivation.latencyLabel(result);
    } finally {
      await IsolatedLatencyCore.close();
    }
  }

  private static latencyLabel(result: LatencyProbeResult): string {
    if (result.delayMs > 0) { return `${result.delayMs} ms`; }
    return result.failKind === LatencyProbeKind.TIMEOUT ? '超时' : '未测得';
  }

  static async clear(profileId: string): Promise<boolean> {
    const chain = ProfileProxyChainStore.load(profileId);
    if (!chain.enabled) { return false; }
    chain.enabled = false;
    ProfileProxyChainStore.save(profileId, chain);
    if (chain.exitProfileId.length === 0) { return true; }
    const alias = chain.kernelExit();
    await SettingsService.patchSettings((settings: AppSettings): void => {
      if (settings.preferredNodeSubscriptionId === profileId && settings.preferredNodeName === alias) {
        settings.preferredNodeId = '';
        settings.preferredNodeName = '';
      }
      settings.preferredNodeNamesBySubscription = AppSettings.forgetPreferredNodeName(
        settings.preferredNodeNamesBySubscription, profileId, alias);
    });
    await SettingsService.flushNow();
    return true;
  }
}

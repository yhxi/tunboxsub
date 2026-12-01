import { AppSettings, AutoSelectModes } from '../models/AppSettings';
import { ProxyNode } from '../models/ProxyNode';
import { ProfileRepository } from '../tunbox/ProfileRepository';
import { AppLogger } from '../utils/AppLogger';
import { ConnState, ConnectionOrchestrator } from './ConnectionOrchestrator';
import { ProfileProxyChainStore } from './ProfileProxyChainStore';
import { SettingsService } from './SettingsService';
import { SubscriptionService } from './SubscriptionService';

export class RouteSwitchAttempt {
  readonly connected: boolean;
  private readonly orchestrator: ConnectionOrchestrator;
  private readonly stopRevision: number;

  constructor(connected: boolean, orchestrator: ConnectionOrchestrator, stopRevision: number) {
    this.connected = connected;
    this.orchestrator = orchestrator;
    this.stopRevision = stopRevision;
  }

  cancelled(): boolean { return this.orchestrator.userStopRevision() !== this.stopRevision; }

  assertCurrent(): void {
    if (this.cancelled()) { throw new Error('切换已取消'); }
  }
}

/** Preference and chain edits are provisional until the online switch succeeds. */
export class RouteSwitch {
  private static busy: boolean = false;

  static async saveNode(node: ProxyNode): Promise<void> {
    await SettingsService.patchSettings((settings: AppSettings): void => {
      settings.autoSelectMode = AutoSelectModes.MANUAL;
      settings.preferredNodeId = node.id;
      settings.preferredNodeName = node.name;
      settings.preferredNodeSubscriptionId = node.subscriptionId;
      if (node.subscriptionId.length > 0 && node.subscriptionId !== 'direct') {
        settings.selectedSubscriptionId = node.subscriptionId;
      }
      settings.preferredNodeNamesBySubscription = AppSettings.rememberPreferredNodeName(
        settings.preferredNodeNamesBySubscription, node.subscriptionId, node.name);
    });
    await SettingsService.flushNow();
  }

  static async run(label: string, nextProfile: string, subs: SubscriptionService,
    orchestrator: ConnectionOrchestrator, apply: (attempt: RouteSwitchAttempt) => Promise<void>): Promise<boolean> {
    if (RouteSwitch.busy) { throw new Error('正在切换线路，请稍候'); }
    RouteSwitch.busy = true;
    const stopRevision = orchestrator.userStopRevision();
    AppStorage.setOrCreate('route_switch_status', `正在切换到 ${label}…`);
    try {
      const oldProfile = ProfileRepository.currentId();
      const oldSettings = await SettingsService.load();
      const oldMode = orchestrator.currentProxyMode(oldSettings.proxyMode);
      const authority = await orchestrator.authorityState();
      const attempt = new RouteSwitchAttempt(authority.connected, orchestrator, stopRevision);
      attempt.assertCurrent();
      if (!authority.connected && (orchestrator.hasPendingConnect() || orchestrator.state === ConnState.CONNECTING
        || orchestrator.state === ConnState.RECOVERING || orchestrator.state === ConnState.RECONNECTING
        || orchestrator.state === ConnState.DISCONNECTING)) { throw new Error('VPN 正在切换，请稍候'); }
      const oldExit = authority.nodeName;
      const oldChainKey = orchestrator.activeProxyChainKey(oldExit);
      const oldChain = ProfileProxyChainStore.load(oldProfile);
      const nextChain = ProfileProxyChainStore.load(nextProfile);
      const oldNode = subs.nodesOf(oldProfile).find(node => node.name === oldExit) ?? new ProxyNode();
      if (oldNode.id.length === 0) {
        oldNode.id = 'core:' + oldExit;
        oldNode.name = oldExit;
        oldNode.originalName = oldExit;
        oldNode.subscriptionId = oldProfile;
      }
      try {
        await apply(attempt);
        attempt.assertCurrent();
        return authority.connected;
      } catch (error) {
        const reason = (error as Error).message || '切换失败';
        try {
          if (ProfileRepository.exists(oldProfile)) { ProfileProxyChainStore.save(oldProfile, oldChain); }
          if (nextProfile !== oldProfile && ProfileRepository.exists(nextProfile)) {
            ProfileProxyChainStore.save(nextProfile, nextChain);
          }
          await ProfileRepository.setCurrent(ProfileRepository.exists(oldProfile) ? oldProfile : '');
          await SettingsService.patchSettings((settings: AppSettings): void => {
            settings.autoSelectMode = oldSettings.autoSelectMode;
            settings.preferSmartSelection = oldSettings.preferSmartSelection;
            settings.automaticGroupNamesBySubscription = oldSettings.automaticGroupNamesBySubscription;
            settings.proxyGroupSelections = oldSettings.proxyGroupSelections;
            settings.preferredNodeId = oldSettings.preferredNodeId;
            settings.preferredNodeName = oldSettings.preferredNodeName;
            settings.preferredNodeSubscriptionId = oldSettings.preferredNodeSubscriptionId;
            settings.preferredNodeNamesBySubscription = oldSettings.preferredNodeNamesBySubscription;
            settings.selectedSubscriptionId = oldSettings.selectedSubscriptionId;
            settings.proxyMode = oldSettings.proxyMode;
          });
          await SettingsService.flushNow();
          attempt.assertCurrent();
        } catch (restoreError) {
          if (attempt.cancelled()) { throw new Error('切换已取消'); }
          AppLogger.warn('RouteSwitch', `restore preferences: ${AppLogger.errText(restoreError)}`);
          throw new Error(`${reason}，原线路设置恢复失败`);
        }
        if (!authority.connected) {
          if (orchestrator.state === ConnState.CONNECTED) {
            // An attempted connection can come up without applying the requested chain.
            await orchestrator.disconnect(true);
          }
          throw new Error(reason);
        }
        AppStorage.setOrCreate('route_switch_status', '正在恢复原线路…');
        let restored = false;
        try {
          const current = await orchestrator.authorityState();
          attempt.assertCurrent();
          if (!ProfileRepository.exists(oldProfile) || oldExit.length === 0) {
            throw new Error('原线路已不可用');
          }
          if (!current.connected || current.nodeName !== oldExit || orchestrator.appliedProfile() !== oldProfile
            || orchestrator.activeProxyChainKey() !== oldChainKey || orchestrator.currentProxyMode() !== oldMode) {
            if (current.connected) {
              await orchestrator.reconnectWithNode(oldNode, subs, 'route-switch-rollback', oldMode);
            } else {
              await orchestrator.connect(oldNode, subs, oldMode);
            }
          }
          const after = await orchestrator.authorityState();
          restored = after.connected && orchestrator.appliedProfile() === oldProfile
            && orchestrator.activeProxyChainKey() === oldChainKey && orchestrator.currentProxyMode() === oldMode
            && (oldSettings.autoSelectMode === AutoSelectModes.AUTO || after.nodeName === oldExit);
        } catch (restoreError) {
          AppLogger.warn('RouteSwitch', `restore original route: ${AppLogger.errText(restoreError)}`);
        }
        attempt.assertCurrent();
        throw new Error(restored ? `${reason}，已恢复原线路` : `${reason}，原线路恢复失败，请重新连接`);
      }
    } finally {
      AppStorage.setOrCreate('node_switch_revision', (AppStorage.get<number>('node_switch_revision') ?? 0) + 1);
      AppStorage.setOrCreate('public_ip_revision', (AppStorage.get<number>('public_ip_revision') ?? 0) + 1);
      AppStorage.setOrCreate('route_switch_status', '');
      RouteSwitch.busy = false;
    }
  }
}

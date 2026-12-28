import { AppSettings } from '../models/AppSettings';
import { ProxyNode } from '../models/ProxyNode';
import { ProfileRepository } from '../tunbox/ProfileRepository';
import { CoreCatalogService } from '../tunbox/CoreCatalogService';
import { ConnectionOrchestrator, ConnState } from './ConnectionOrchestrator';
import { ManualBackupPolicy } from './ManualBackupPolicy';
import { NetTypes } from './NetworkStateWatcher';
import { SettingsService } from './SettingsService';
import { SubscriptionService } from './SubscriptionService';

export class ManualBackupRecovery {
  static async switchNode(orch: ConnectionOrchestrator, subs: SubscriptionService, settings: AppSettings,
    restorePrimary: boolean, active: () => boolean): Promise<boolean> {
    const profile = settings.manualBackupProfileId;
    const from = restorePrimary ? settings.manualBackupNode : settings.manualBackupPrimary;
    const to = restorePrimary ? settings.manualBackupPrimary : settings.manualBackupNode;
    const revision = ProfileRepository.revisionOf(profile);
    const network = orch.currentNetworkType();
    const networkGeneration = orch.networkGeneration();
    const current = (allowDestination: boolean = false): boolean => active() && orch.state === ConnState.CONNECTED
      && (network === NetTypes.WIFI || network === NetTypes.CELLULAR || network === NetTypes.ETHERNET)
      && orch.networkGeneration() === networkGeneration && orch.currentNetworkType() === network
      && profile === ProfileRepository.currentId() && profile === orch.appliedProfile()
      && revision.length > 0 && revision === ProfileRepository.revisionOf(profile)
      && (orch.getCurrentConnectionTarget()?.nodeName === from
        || (allowDestination && orch.getCurrentConnectionTarget()?.nodeName === to))
      && orch.currentProxyMode(settings.proxyMode) !== 'direct' && orch.activeProxyChainKey().length === 0;
    const checking = (): boolean => current() && !orch.isRestarting();
    if (!ManualBackupPolicy.configured(settings, profile, settings.manualBackupPrimary) || !checking()) { return false; }
    const session = await SettingsService.loadSnapshot();
    if (!checking()) { return false; }
    const api = await orch.activeTunnelLatencyApi(session);
    if (api === null || !checking()) { return false; }
    await CoreCatalogService.refresh(api, true, profile, checking);
    if (!checking()) { return false; }
    const target = ManualBackupPolicy.candidates(subs.nodesOf(profile), profile, from, subs.listHiddenKeys())
      .find((node: ProxyNode): boolean => node.name === to);
    if (target === undefined) { return false; }
    const url = AppSettings.DEFAULT_TEST_URL;
    if (!restorePrimary) {
      const primary = await api.testLatencyDetailed(from, url, 3000);
      if (!checking() || !primary.isVerdict || primary.delayMs > 0) { return false; }
    }
    const destination = await api.testLatencyDetailed(to, url, 3000);
    if (!checking() || !destination.isVerdict || destination.delayMs <= 0) { return false; }
    const route = orch.getCurrentConnectionTarget();
    if (route === null || route.groupName.length === 0) { return false; }
    const group = await api.readKernelSelection(route.groupName);
    if (group === null || group.group !== route.groupName || group.now !== from) { return false; }
    const latest = await SettingsService.load();
    const latestSession = await SettingsService.loadSnapshot();
    if (!checking() || !ManualBackupPolicy.samePair(settings, latest)
      || !latestSession.desiredConnected || latestSession.phase !== 'connected'
      || latestSession.sessionGeneration !== session.sessionGeneration) { return false; }
    const pairStillSaved = (): boolean => {
      const saved = SettingsService.peek();
      return saved !== null && ManualBackupPolicy.samePair(settings, saved);
    };
    const switched = group.leafMembers.includes(to)
      ? await orch.switchNodeHot(to, target, (): boolean => current(true) && !orch.isRestarting() && pairStillSaved())
      : await orch.reconnectWithNode(target, subs, restorePrimary ? 'manual-backup-restore' : 'manual-backup', '',
        (): boolean => current() && pairStillSaved());
    return switched && orch.appliedProfile() === profile && orch.currentNodeName() === to;
  }
}

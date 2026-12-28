import { ProxyNode } from '../models/ProxyNode';
import { AppSettings, AutoSelectModes } from '../models/AppSettings';
import { CoreNodeBridge } from '../tunbox/CoreNodeBridge';
import { isBuiltinPolicy } from '../tunbox/CoreCatalogService';
import { NodeTruth } from '../tunbox/NodeTruth';

export class ManualBackupPolicy {
  static candidates(nodes: ProxyNode[], profile: string, main: string, hiddenKeys: string[]): ProxyNode[] {
    const scope = NodeTruth.scope(profile);
    if (scope.kernel) {
      // The running catalog also owns provider/YAML nodes that have no server or port in the UI model.
      return CoreNodeBridge.toProxyNodes(NodeTruth.leaves(scope, 'rule', hiddenKeys)
        .filter(node => node.name !== main), profile);
    }
    return nodes.filter((node: ProxyNode): boolean => node.subscriptionId === profile && node.name !== main
      && node.name.length > 0 && !isBuiltinPolicy(node.name) && !NodeTruth.hidden(node.name, hiddenKeys)
      && node.server.length > 0 && node.port > 0
      && nodes.filter((item: ProxyNode): boolean => item.subscriptionId === profile && item.name === node.name).length === 1);
  }

  static configured(settings: AppSettings, profile: string, active: string): boolean {
    return settings.autoSelectMode === AutoSelectModes.MANUAL && profile.length > 0
      && settings.manualBackupProfileId === profile && settings.manualBackupPrimary === active
      && active.length > 0 && settings.manualBackupNode.length > 0 && settings.manualBackupNode !== active;
  }

  static samePair(a: AppSettings, b: AppSettings): boolean {
    return a.manualBackupProfileId === b.manualBackupProfileId && a.manualBackupPrimary === b.manualBackupPrimary
      && a.manualBackupNode === b.manualBackupNode && a.autoSelectMode === b.autoSelectMode;
  }
}

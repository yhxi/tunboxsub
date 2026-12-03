import { coreBridge } from '../../core/CoreBridge';
import { ProfileRepository } from '../tunbox/ProfileRepository';

export class ProfileNodeChanges {
  static nodes(config: Record<string, Object>): Map<string, Record<string, Object>> {
    const nodes = new Map<string, Record<string, Object>>();
    const proxies = config['proxies'];
    if (!Array.isArray(proxies)) { return nodes; }
    for (const value of proxies as Object[]) {
      if (value === null || typeof value !== 'object') { continue; }
      const proxy = value as Record<string, Object>;
      const name = proxy['name'];
      if (typeof name === 'string' && name.length > 0) { nodes.set(name, proxy); }
    }
    return nodes;
  }

  static signatures(config: Record<string, Object>): Map<string, string> {
    const values = new Map<string, string>();
    ProfileNodeChanges.nodes(config).forEach((proxy: Record<string, Object>, name: string): void => {
      const fields = Object.keys(proxy).sort().filter((key: string): boolean => key !== 'name');
      values.set(name, JSON.stringify(fields.map((key: string): Object => [key, proxy[key]])));
    });
    return values;
  }

  static describe(before: Record<string, Object> | undefined, after: Record<string, Object> | undefined): string {
    if (before === undefined || after === undefined) { return '参数变化'; }
    const labels: string[] = [];
    if (before['server'] !== after['server']) { labels.push('服务器'); }
    if (before['port'] !== after['port']) { labels.push('端口'); }
    if (before['type'] !== after['type']) { labels.push('协议'); }
    const credentialKeys = ['password', 'uuid', 'token', 'auth', 'username', 'private-key', 'psk'];
    if (credentialKeys.some((key: string): boolean => JSON.stringify(before[key]) !== JSON.stringify(after[key]))) {
      labels.push('凭据');
    }
    return labels.length > 0 ? labels.join('、') + '变化' : '其他节点参数变化';
  }

  static async activeImpact(id: string, previousRevision: string, name: string): Promise<string> {
    const previous = ProfileRepository.previous(id);
    const revision = ProfileRepository.revisionOf(id);
    if (name.length === 0 || previous.length === 0 || revision === previousRevision
      || ProfileRepository.fingerprint(previous) !== previousRevision) { return ''; }
    const versions = await Promise.all([coreBridge.getProfileBase(ProfileRepository.previousPath(id)),
      coreBridge.getProfileBase(ProfileRepository.pathOf(id))]);
    if (ProfileRepository.revisionOf(id) !== revision
      || ProfileRepository.fingerprint(ProfileRepository.previous(id)) !== previousRevision) { return ''; }
    const oldNodes = ProfileNodeChanges.nodes(versions[0].config);
    const newNodes = ProfileNodeChanges.nodes(versions[1].config);
    if (!oldNodes.has(name)) { return ''; }
    if (!newNodes.has(name)) { return '更新前使用的节点已移除或改名'; }
    if (ProfileNodeChanges.signatures(versions[0].config).get(name)
      === ProfileNodeChanges.signatures(versions[1].config).get(name)) { return '当前节点参数未变化'; }
    return '更新前使用的节点 · ' + ProfileNodeChanges.describe(oldNodes.get(name), newNodes.get(name));
  }
}

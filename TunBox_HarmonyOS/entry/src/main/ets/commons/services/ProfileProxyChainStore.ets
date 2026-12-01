import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { ProfileRepository } from '../tunbox/ProfileRepository';
import { coreBridge } from '../../core/CoreBridge';
import { privateFs } from './PrivateFileStore';
import { ProfileProxyChain, ProxyChainPreset } from './ProfileProxyChain';

const MAX_BYTES = 16 * 1024;

export class ProfileProxyChainStore {
  private static path(id: string): string {
    return ProfileRepository.pathOf(id) + '.proxy-chain.json';
  }

  static load(id: string): ProfileProxyChain {
    const chain = new ProfileProxyChain();
    if (id.length === 0) { return chain; }
    const data = privateFs.readCapped(ProfileProxyChainStore.path(id), MAX_BYTES);
    if (!data.ok || data.truncated) { return chain; }
    try {
      const saved = JSON.parse(data.text) as ProfileProxyChain;
      chain.entry = typeof saved.entry === 'string' ? saved.entry : '';
      chain.exit = typeof saved.exit === 'string' ? saved.exit : '';
      chain.entryProfileId = typeof saved.entryProfileId === 'string' ? saved.entryProfileId : '';
      chain.exitProfileId = typeof saved.exitProfileId === 'string' ? saved.exitProfileId : '';
      chain.enabled = saved.enabled === true;
    } catch (_error) {
      return new ProfileProxyChain();
    }
    return chain;
  }

  static selectedPresetKey(id: string): string {
    if (id.length === 0) { return ''; }
    const chain = ProfileProxyChainStore.load(id);
    if (!chain.enabled || chain.entry.length === 0 || chain.exit.length === 0) { return ''; }
    const preset = new ProxyChainPreset();
    preset.entry = chain.entry;
    preset.exit = chain.exit;
    preset.entrySource = chain.entryProfileId || id;
    preset.exitSource = chain.exitProfileId || id;
    return preset.key();
  }

  static save(id: string, chain: ProfileProxyChain): void {
    if (!ProfileRepository.exists(id)) { throw new Error('当前订阅配置不存在'); }
    const saved = new ProfileProxyChain();
    saved.entry = chain.entry;
    saved.exit = chain.exit;
    saved.entryProfileId = chain.entryProfileId;
    saved.exitProfileId = chain.exitProfileId;
    saved.enabled = chain.enabled;
    const body = JSON.stringify(saved);
    if (util.TextEncoder.create('utf-8').encodeInto(body).byteLength > MAX_BYTES) {
      throw new Error('节点名称过长，无法保存');
    }
    const path = ProfileProxyChainStore.path(id);
    const temp = path + '.' + util.generateRandomUUID();
    try {
      privateFs.writePrivate(temp, body);
      fs.renameSync(temp, path);
    } finally {
      privateFs.remove(temp);
    }
  }

  static async resolve(chain: ProfileProxyChain): Promise<ProfileProxyChain> {
    if (!chain.enabled) { return chain; }
    if (chain.entryProfileId.length > 0 && chain.entryProfileId === chain.exitProfileId) {
      const nodes = await ProfileProxyChainStore.readEndpoints(chain.entryProfileId);
      chain.externalEntry = nodes.find(node => node['name'] === chain.entry) ?? null;
      chain.externalExit = nodes.find(node => node['name'] === chain.exit) ?? null;
      return chain;
    }
    if (chain.entryProfileId.length > 0) {
      const nodes = await ProfileProxyChainStore.readEndpoints(chain.entryProfileId);
      chain.externalEntry = nodes.find(node => node['name'] === chain.entry) ?? null;
    }
    if (chain.exitProfileId.length > 0) {
      const nodes = await ProfileProxyChainStore.readEndpoints(chain.exitProfileId);
      chain.externalExit = nodes.find(node => node['name'] === chain.exit) ?? null;
    }
    return chain;
  }

  private static async readEndpoints(id: string): Promise<Record<string, Object>[]> {
    if (!ProfileRepository.exists(id)) { return []; }
    const base = await coreBridge.getProfileBase(ProfileRepository.pathOf(id));
    return ProfileProxyChain.endpoints(base.config);
  }

  static remove(id: string): void {
    if (id.length > 0) { privateFs.remove(ProfileProxyChainStore.path(id)); }
  }
}

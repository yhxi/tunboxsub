import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { coreBridge } from '../../core/CoreBridge';
import { AppSettings, AppSettingsJson } from '../models/AppSettings';
import { Subscription } from '../models/Subscription';
import { ProxyNode } from '../models/ProxyNode';
import { ProxyGroup, ProxyGroupJson } from '../models/ProxyGroup';
import { SettingsService } from './SettingsService';
import { SubscriptionService, SubscriptionJson, ProxyNodeJson } from './SubscriptionService';
import { CredentialStore, SubscriptionCredentialSource } from './CredentialStore';
import { ProfileRepository } from '../tunbox/ProfileRepository';
import { ImportFilePolicy } from './ImportFilePolicy';
import { AppLogger } from '../utils/AppLogger';
import { privateFs } from './PrivateFileStore';
import { BackupCrypto } from './BackupCrypto';
import { ProfileOverrideStore } from './ProfileOverrideStore';
import { ProfileProxyChain } from './ProfileProxyChain';
import { ProfileProxyChainStore } from './ProfileProxyChainStore';
import { SubscriptionDomainRule } from './SubscriptionDomainRule';
import { SubscriptionDomainRuleStore } from './SubscriptionDomainRuleStore';

const TAG = 'BackupRestore';
export const BACKUP_APP = 'TunBox';
export const BACKUP_VERSION = '2.2';

/** 单份订阅的配置原文（含节点密码，恢复后无需联网即可起隧道）。 */
export class ProfileBackupEntry {
  id: string = '';
  yaml: string = '';
  domainRules: SubscriptionDomainRule[] = [];
  chain: ProfileProxyChain = new ProfileProxyChain();
  overrideYaml: string = '';
}

/** 订阅自定义 header 值（只存在 Asset，不进 preferences）。 */
export class SubscriptionSecretEntry {
  id: string = '';
  headerValue: string = '';
}

export class BackupFile {
  app: string = BACKUP_APP;
  version: string = BACKUP_VERSION;
  exportTime: string = '';
  subscriptions: SubscriptionJson[] = [];
  nodes: ProxyNodeJson[] = [];
  proxyGroups: ProxyGroupJson[] = [];
  hiddenNodes: string[] = [];
  settings: AppSettingsJson | null = null;
  /** 2.1 起：配置原文（内核真正的节点来源） */
  profiles: ProfileBackupEntry[] = [];
  /** 2.1 起：订阅 header 凭据 */
  subscriptionSecrets: SubscriptionSecretEntry[] = [];
  /** 2.1 起：导出时的当前订阅（恢复后直接切回它） */
  currentProfileId: string = '';
  replaceSubscriptions: boolean = false;
}

export class RestoreOutcome {
  ok: boolean = false;
  message: string = '';
  subCount: number = 0;
  nodeCount: number = 0;
}

/**
 * profile 原文写回结果。分开计数是为了**不再静默跳过**：
 * 旧实现遇到超大 profile 直接 continue，用户只看到「恢复了 N 份」，
 * 无从得知哪一份没回来、为什么 —— 而缺原文的订阅会直接连不上。
 */
class PreparedBackup {
  subscriptions: Subscription[] = [];
  nodes: ProxyNode[] = [];
  groups: ProxyGroup[] = [];
  hidden: string[] = [];
  profiles: ProfileBackupEntry[] = [];
  secrets: SubscriptionCredentialSource[] = [];
  settings: AppSettings | null = null;
  currentId: string = '';
  replacesSubscriptions: boolean = true;
  includesExtras: boolean = false;
}

export class BackupRestoreService {
  private static missingSubscriptions(incoming: Subscription[], existing: Subscription[]): Subscription[] {
    const ids = new Set<string>(existing.map((sub: Subscription): string => sub.id));
    const names = new Set<string>(existing.map((sub: Subscription): string => sub.name.trim().toLowerCase()));
    const urls = new Set<string>(existing.map((sub: Subscription): string => sub.url.trim()).filter((url: string): boolean => /^https?:/i.test(url)));
    return incoming.filter((sub: Subscription): boolean => {
      const name = sub.name.trim().toLowerCase();
      const url = sub.url.trim();
      if (ids.has(sub.id) || names.has(name) || urls.has(url) || ProfileRepository.exists(sub.id)) { return false; }
      ids.add(sub.id);
      names.add(name);
      if (/^https?:/i.test(url)) { urls.add(url); }
      return true;
    });
  }

  static previewImport(text: string): string {
    const backup = BackupRestoreService.prepare(text);
    if (!backup.replacesSubscriptions) { return '将恢复自定义规则和设置，保留本机订阅。'; }
    const names = backup.subscriptions.slice(0, 5).map((sub: Subscription): string => sub.name).join('、');
    const existing = SubscriptionService.instance().subscriptions;
    const added = BackupRestoreService.missingSubscriptions(backup.subscriptions, existing).length;
    const sameName = backup.subscriptions.filter((sub: Subscription): boolean => existing.some(
      (local: Subscription): boolean => local.name.trim().toLowerCase() === sub.name.trim().toLowerCase())).length;
    return '只添加缺少的订阅：新增 ' + added + '，跳过 ' + (backup.subscriptions.length - added)
      + '（与本机同名 ' + sameName + '）。\n覆盖恢复：替换本机 ' + existing.length + ' 个订阅及其节点和代理组。\n'
      + '备份含 ' + backup.subscriptions.length + ' 个订阅、' + backup.nodes.length + ' 个节点、'
      + backup.profiles.length + ' 份配置。'
      + (names.length > 0 ? '\n订阅：' + names : '')
      + (backup.settings === null ? '' : '\n自定义规则和设置也将恢复。');
  }

  /** 导出（含 settings 全量快照 + 配置原文 + 订阅凭据）—— HomePage 备份弹窗调用此入口。
   *  2.1 起备份是自包含的：只带订阅元数据时，卸载重装后既没有 profiles/*.yaml
   *  （内核节点来源）也没有 Asset 里的节点密码，恢复后就会「选不了节点 / 连不上」。 */
  static async exportJsonWithSettings(settings: AppSettings): Promise<string> {
    const svc = SubscriptionService.instance();
    const subsJson: SubscriptionJson[] = [];
    for (const s of svc.subscriptions) {
      subsJson.push(Subscription.toJson(s));
    }
    const nodesJson: ProxyNodeJson[] = [];
    for (const n of svc.nodes) {
      nodesJson.push(ProxyNodeJson.fromNode(n));
    }
    const file = new BackupFile();
    file.exportTime = new Date().toISOString();
    file.subscriptions = subsJson;
    file.nodes = nodesJson;
    file.proxyGroups = BackupRestoreService.groupsToJson();
    file.hiddenNodes = svc.listHiddenKeys();
    file.settings = settings.toJson();
    file.replaceSubscriptions = svc.subscriptions.length > 0;
    file.profiles = BackupRestoreService.collectProfiles(svc);
    file.subscriptionSecrets = await BackupRestoreService.collectSubscriptionSecrets(svc);
    file.currentProfileId = ProfileRepository.isReady() ? ProfileRepository.currentId() : '';
    return JSON.stringify(file, null, 2);
  }

  /** 收集每份订阅的配置原文（内核真正的节点来源，含节点密码）。 */
  private static collectProfiles(svc: SubscriptionService): ProfileBackupEntry[] {
    const out: ProfileBackupEntry[] = [];
    if (!ProfileRepository.isReady()) {
      return out;
    }
    for (const s of svc.subscriptions) {
      if (!ProfileRepository.exists(s.id)) {
        continue;
      }
      const yaml = ProfileRepository.read(s.id);
      if (yaml.length === 0) { throw new Error('无法读取订阅配置：' + s.name); }
      const entry = new ProfileBackupEntry();
      entry.id = s.id;
      entry.yaml = yaml;
      entry.domainRules = SubscriptionDomainRuleStore.load(s.id);
      entry.chain = ProfileProxyChainStore.load(s.id);
      entry.overrideYaml = ProfileOverrideStore.get(s.id);
      out.push(entry);
    }
    return out;
  }

  /** 收集订阅自定义 header 值（Asset Store 里，卸载即丢）。 */
  private static async collectSubscriptionSecrets(svc: SubscriptionService): Promise<SubscriptionSecretEntry[]> {
    const out: SubscriptionSecretEntry[] = [];
    for (const s of svc.subscriptions) {
      const value = await CredentialStore.subscriptionCredential(s.id, '');
      if (value.length === 0) {
        continue;
      }
      const entry = new SubscriptionSecretEntry();
      entry.id = s.id;
      entry.headerValue = value;
      out.push(entry);
    }
    return out;
  }

  private static groupsToJson(): ProxyGroupJson[] {
    const svc = SubscriptionService.instance();
    const out: ProxyGroupJson[] = [];
    for (const g of svc.proxyGroups) {
      out.push(ProxyGroup.toJson(g));
    }
    return out;
  }

  /** 默认备份文件名 TunboxSub_vpn_backup_YYYY-MM-DD.json（导入不校验 app 字段，旧 Nexus 备份仍可导入） */
  static defaultFileName(): string {
    const d = new Date();
    const mm = `0${d.getMonth() + 1}`.slice(-2);
    const dd = `0${d.getDate()}`.slice(-2);
    return `TunboxSub_vpn_backup_${d.getFullYear()}-${mm}-${dd}.json`;
  }

  private static prepare(text: string): PreparedBackup {
    const parsed = JSON.parse(text) as BackupFile;
    if (parsed === null || !Array.isArray(parsed.subscriptions)) { throw new Error('备份缺少订阅数据'); }
    const backup = new PreparedBackup();
    backup.includesExtras = parsed.version === BACKUP_VERSION;
    const ids = new Set<string>();
    const paths = new Set<string>();
    for (const item of parsed.subscriptions) {
      if (item === null || typeof item.id !== 'string' || item.id.length === 0 || item.id.length > 160
        || typeof item.name !== 'string' || item.name.length === 0) { throw new Error('备份包含无效订阅'); }
      const path = ProfileRepository.pathOf(item.id);
      if (ids.has(item.id) || paths.has(path)) { throw new Error('备份包含重复的订阅标识'); }
      ids.add(item.id);
      paths.add(path);
      const sub = Subscription.fromPersistJson(item);
      sub.url = typeof item.url === 'string' ? item.url : '';
      sub.headerName = typeof item.headerName === 'string' ? item.headerName : '';
      sub.headerValue = typeof item.headerValue === 'string' ? item.headerValue : '';
      sub.nodeCount = Number.isFinite(item.nodeCount) ? item.nodeCount : 0;
      sub.sortOrder = Number.isFinite(item.sortOrder) ? item.sortOrder : 0;
      sub.lastFetchedAt = Number.isFinite(item.lastFetchedAt) ? item.lastFetchedAt : 0;
      sub.lastRefreshResult = typeof item.lastRefreshResult === 'string' ? item.lastRefreshResult : '';
      sub.enabled = item.enabled !== false;
      backup.subscriptions.push(sub);
    }
    backup.replacesSubscriptions = backup.subscriptions.length > 0
      || (backup.includesExtras && parsed.replaceSubscriptions === true);
    if (parsed.settings !== null && typeof parsed.settings === 'object' && !Array.isArray(parsed.settings)) {
      backup.settings = AppSettings.fromJson(parsed.settings);
    }
    if (!backup.replacesSubscriptions && backup.settings === null) { throw new Error('备份中没有可恢复的数据'); }
    if (Array.isArray(parsed.nodes) && parsed.nodes.length > 0) {
      backup.nodes = SubscriptionService.mapNodes(parsed.nodes).filter((node: ProxyNode): boolean =>
        ids.has(node.subscriptionId));
    }
    if (Array.isArray(parsed.proxyGroups) && parsed.proxyGroups.length > 0) {
      backup.groups = SubscriptionService.parseGroups(parsed.proxyGroups).filter((group: ProxyGroup): boolean =>
        ids.has(group.subscriptionId));
    }
    if (Array.isArray(parsed.hiddenNodes)) {
      backup.hidden = parsed.hiddenNodes.filter((key: string): boolean =>
        typeof key === 'string' && key.length > 0 && key.length <= 4096);
    }

    const profileIds = new Set<string>();
    const encoder = util.TextEncoder.create('utf-8');
    for (const entry of Array.isArray(parsed.profiles) ? parsed.profiles : []) {
      if (entry === null || !ids.has(entry.id) || profileIds.has(entry.id) || typeof entry.yaml !== 'string'
        || entry.yaml.trim().length === 0 || encoder.encodeInto(entry.yaml).byteLength > ImportFilePolicy.YAML_MAX_BYTES) {
        throw new Error('备份包含无效或超限的配置文件');
      }
      profileIds.add(entry.id);
      const profile = new ProfileBackupEntry();
      profile.id = entry.id;
      profile.yaml = entry.yaml;
      if (backup.includesExtras) {
        profile.overrideYaml = typeof entry.overrideYaml === 'string' ? entry.overrideYaml : '';
        if (profile.overrideYaml.length > ImportFilePolicy.YAML_OVERRIDE_MAX_CHARS) {
          throw new Error('备份包含超限的 YAML 覆写');
        }
        for (const item of Array.isArray(entry.domainRules) ? entry.domainRules : []) {
          if (item === null || typeof item.domain !== 'string' || typeof item.target !== 'string'
            || typeof item.suffix !== 'boolean') { throw new Error('备份包含无效的域名规则'); }
          const rule = new SubscriptionDomainRule(item.domain, item.suffix, item.target);
          if (!rule.valid() || profile.domainRules.some((old: SubscriptionDomainRule): boolean => old.key() === rule.key())) {
            throw new Error('备份包含无效或重复的域名规则');
          }
          profile.domainRules.push(rule);
        }
        if (profile.domainRules.length > SubscriptionDomainRuleStore.MAX_RULES) { throw new Error('备份域名规则超限'); }
        if (entry.chain !== null && typeof entry.chain === 'object') {
          const chain = profile.chain;
          chain.entry = typeof entry.chain.entry === 'string' ? entry.chain.entry : '';
          chain.exit = typeof entry.chain.exit === 'string' ? entry.chain.exit : '';
          chain.entryProfileId = typeof entry.chain.entryProfileId === 'string' ? entry.chain.entryProfileId : '';
          chain.exitProfileId = typeof entry.chain.exitProfileId === 'string' ? entry.chain.exitProfileId : '';
          chain.enabled = entry.chain.enabled === true;
          if (chain.enabled && (chain.entry.length === 0 || chain.exit.length === 0)) {
            throw new Error('备份包含不完整的链式代理');
          }
        }
      }
      backup.profiles.push(profile);
    }
    const secretIds = new Set<string>();
    for (const entry of Array.isArray(parsed.subscriptionSecrets) ? parsed.subscriptionSecrets : []) {
      if (entry === null || !ids.has(entry.id) || secretIds.has(entry.id)
        || typeof entry.headerValue !== 'string' || entry.headerValue.length === 0) {
        throw new Error('备份包含无效的订阅凭据');
      }
      secretIds.add(entry.id);
      const source = new SubscriptionCredentialSource();
      source.id = entry.id;
      source.headerValue = entry.headerValue;
      backup.secrets.push(source);
    }
    backup.currentId = typeof parsed.currentProfileId === 'string' && ids.has(parsed.currentProfileId)
      ? parsed.currentProfileId : '';
    return backup;
  }

  private static snapshotPath(context: Context): string { return context.filesDir + '/before-restore.enc'; }

  static hasRecoverySnapshot(context: Context): boolean {
    return privateFs.exists(BackupRestoreService.snapshotPath(context));
  }

  static async recoverySnapshot(context: Context): Promise<string> {
    const file = privateFs.readCapped(BackupRestoreService.snapshotPath(context), ImportFilePolicy.BACKUP_JSON_MAX_BYTES * 2);
    if (!file.ok || file.truncated) { throw new Error('无法读取恢复前快照'); }
    const decoded = BackupCrypto.decrypt(file.text, await CredentialStore.backupRecoveryPassword());
    if (!decoded.ok) { throw new Error('无法解密恢复前快照'); }
    return decoded.text;
  }

  private static async saveSnapshot(context: Context, text: string): Promise<void> {
    const password = await CredentialStore.backupRecoveryPassword(true);
    const encrypted = BackupCrypto.encrypt(text, password);
    if (!encrypted.ok) { throw new Error('无法加密恢复前快照'); }
    const path = BackupRestoreService.snapshotPath(context);
    const temp = path + '.tmp';
    try {
      privateFs.writePrivate(temp, encrypted.text);
      fs.renameSync(temp, path);
    } finally { privateFs.remove(temp); }
  }

  private static async validateProfiles(backup: PreparedBackup): Promise<void> {
    if (backup.replacesSubscriptions && !ProfileRepository.isReady()) { throw new Error('订阅配置尚未就绪'); }
    for (const entry of backup.profiles) {
      const path = ProfileRepository.pathOf(entry.id) + '.restore-' + util.generateRandomUUID();
      try {
        await coreBridge.validateProfile(entry.yaml, '', path);
        if (entry.overrideYaml.length > 0) { await coreBridge.decodeYaml(entry.overrideYaml); }
      } finally { privateFs.remove(path); }
    }
  }

  private static async commit(backup: PreparedBackup, service: SubscriptionService, keepCurrent: boolean = false): Promise<void> {
    for (const entry of backup.profiles) {
      if (!ProfileRepository.write(entry.id, entry.yaml)) { throw new Error('写入订阅配置失败'); }
      if (backup.includesExtras) {
        SubscriptionDomainRuleStore.save(entry.id, entry.domainRules);
        ProfileProxyChainStore.save(entry.id, entry.chain);
        if (!await ProfileOverrideStore.set(entry.id, entry.overrideYaml)) { throw new Error('保存订阅覆写失败'); }
      }
    }
    if (backup.secrets.length > 0) {
      const report = await CredentialStore.canonicalize([], backup.secrets, true);
      if (report.failed > 0 || report.storeUnavailable) { throw new Error('订阅凭据保存失败'); }
    }
    if (backup.settings !== null) {
      await SettingsService.save(backup.settings);
      await SettingsService.flushNow();
    }
    if (backup.replacesSubscriptions) {
      const current = backup.currentId.length > 0 && ProfileRepository.exists(backup.currentId) ? backup.currentId
        : (backup.subscriptions.find((sub: Subscription): boolean =>
          sub.enabled && ProfileRepository.exists(sub.id))?.id ?? '');
      if (!keepCurrent) { await ProfileRepository.setCurrent(current, true); }
      await service.restoreBackup(backup.subscriptions, backup.nodes, backup.groups, backup.hidden);
    }
  }

  static async importJsonText(text: string, context: Context, mergeMissing: boolean = false): Promise<RestoreOutcome> {
    const result = new RestoreOutcome();
    const service = SubscriptionService.instance();
    try {
      await service.init(context);
      await SettingsService.init(context);
      const backup = BackupRestoreService.prepare(text);
      return await service.runProfileMaintenance(async (): Promise<RestoreOutcome> => {
        let newCount = 0;
        let newNodes = 0;
        let addedIds: Set<string> = new Set<string>();
        if (mergeMissing) {
          const additions = BackupRestoreService.missingSubscriptions(backup.subscriptions, service.subscriptions);
          newCount = additions.length;
          if (newCount === 0) {
            result.message = '没有缺少的订阅';
            return result;
          }
          addedIds = new Set<string>(additions.map((sub: Subscription): string => sub.id));
          const addedNodes = backup.nodes.filter((node: ProxyNode): boolean => addedIds.has(node.subscriptionId));
          newNodes = addedNodes.length;
          backup.subscriptions = service.subscriptions.concat(additions);
          backup.nodes = service.nodes.concat(addedNodes);
          backup.groups = service.proxyGroups.concat(backup.groups.filter((group: ProxyGroup): boolean =>
            addedIds.has(group.subscriptionId)));
          backup.hidden = service.listHiddenKeys().concat(backup.hidden.filter((key: string): boolean =>
            addedIds.has(key.split('|')[0])));
          backup.profiles = backup.profiles.filter((profile: ProfileBackupEntry): boolean => addedIds.has(profile.id));
          backup.secrets = backup.secrets.filter((secret: SubscriptionCredentialSource): boolean => addedIds.has(secret.id));
          backup.settings = null;
          backup.currentId = ProfileRepository.currentId();
        }
        await BackupRestoreService.validateProfiles(backup);
        const settings = await SettingsService.load();
        if (backup.settings !== null) { backup.settings.proxyMode = settings.proxyMode; }

        const snapshot = JSON.parse(await BackupRestoreService.exportJsonWithSettings(settings)) as BackupFile;
        snapshot.replaceSubscriptions = true;
        const recoveryText = JSON.stringify(snapshot);
        const recovery = BackupRestoreService.prepare(recoveryText);
        const writtenOnlyByImport = backup.profiles.filter((profile: ProfileBackupEntry): boolean =>
          !ProfileRepository.exists(profile.id));
        await BackupRestoreService.saveSnapshot(context, recoveryText);
        try {
          await BackupRestoreService.commit(backup, service, mergeMissing);
        } catch (error) {
          try {
            await BackupRestoreService.commit(recovery, service);
            for (const entry of writtenOnlyByImport) {
              SubscriptionDomainRuleStore.remove(entry.id);
              ProfileProxyChainStore.remove(entry.id);
              if (!await ProfileOverrideStore.set(entry.id, '')) { throw new Error('清理订阅覆写失败'); }
              ProfileRepository.remove(entry.id);
            }
            result.message = '恢复失败，已回退到原配置';
          } catch (rollbackError) {
            AppLogger.warn(TAG, 'restore rollback failed: ' + AppLogger.errText(rollbackError));
            result.message = '恢复未完成，请在备份页使用恢复前快照';
          }
          AppLogger.warn(TAG, 'restore failed: ' + AppLogger.errText(error));
          return result;
        }
        const pending = backup.subscriptions.filter((sub: Subscription): boolean =>
          (!mergeMissing || addedIds.has(sub.id)) && sub.enabled && !ProfileRepository.exists(sub.id) && /^https?:\/\//i.test(sub.url))
          .map((sub: Subscription): string => sub.id);
        if (pending.length > 0) {
          setTimeout((): void => {
            for (const id of pending) {
              service.refreshSubscription(id).catch((error: Error): void => {
                AppLogger.warn(TAG, 'post-restore refresh failed: ' + AppLogger.errText(error));
              });
            }
          }, 800);
        }
        result.ok = true;
        result.subCount = mergeMissing ? newCount : backup.subscriptions.length;
        result.nodeCount = mergeMissing ? newNodes : backup.nodes.length;
        result.message = backup.replacesSubscriptions ? '已恢复 ' + result.subCount + ' 个订阅、'
          + result.nodeCount + ' 个节点' : '已恢复自定义规则和设置';
        if (mergeMissing) { result.message = '已添加 ' + newCount + ' 个订阅、' + newNodes + ' 个节点'; }
        if (pending.length > 0) { result.message += '，' + pending.length + ' 个旧订阅待刷新'; }
        return result;
      });
    } catch (error) {
      AppLogger.warn(TAG, 'backup rejected: ' + AppLogger.errText(error));
      result.message = (error as Error).message || '备份校验失败，配置未修改';
      return result;
    }
  }
}

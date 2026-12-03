import { ProfileNodeChanges } from '../commons/services/ProfileNodeChanges';
import { promptAction, router } from '@kit.ArkUI';
import { coreBridge } from '../core/CoreBridge';
import { TopNavBar } from '../components/TopNavBar';
import { RouteLogRows } from '../components/RouteLogRows';
import { ProfileRepository } from '../commons/tunbox/ProfileRepository';
import { ProxyChainPreset } from '../commons/services/ProfileProxyChain';
import { ProfileProxyChainStore } from '../commons/services/ProfileProxyChainStore';
import { SubscriptionService } from '../commons/services/SubscriptionService';
import { ConnectionOrchestrator } from '../commons/services/ConnectionOrchestrator';
import { SettingsService } from '../commons/services/SettingsService';
import { Ui } from '../theme/UiTokens';

class HistoryParams {
  profileId: string = '';
}

class HistoryRow {
  readonly kind: string;
  readonly name: string;
  readonly before: string;

  constructor(kind: string, name: string, before: string = '') {
    this.kind = kind;
    this.name = name;
    this.before = before;
  }
}

@Entry
@Component
struct ProfileHistoryPage {
  @StorageLink('theme_revision') private themeRevision: number = 0;
  @State private busy: boolean = false;
  @State private ready: boolean = false;
  @State private notice: string = '';
  @State private summary: string = '';
  @State private warning: string = '';
  @State private count: number = 0;
  private profileId: string = '';
  private revision: string = '';
  private previousRevision: string = '';
  private readonly rows: RouteLogRows<HistoryRow> = new RouteLogRows<HistoryRow>();

  aboutToAppear(): void {
    this.profileId = (router.getParams() as HistoryParams | undefined)?.profileId ?? '';
    this.load();
  }

  private async load(): Promise<void> {
    this.ready = false;
    this.warning = '';
    this.rows.replace([]);
    this.count = 0;
    const id = this.profileId;
    const previous = ProfileRepository.previous(id);
    if (previous.length === 0) {
      this.summary = '暂无上一版。订阅下一次刷新有变更时会保留旧配置。';
      return;
    }
    this.summary = '正在读取配置差异…';
    try {
      this.revision = ProfileRepository.revisionOf(id);
      this.previousRevision = ProfileRepository.fingerprint(previous);
      const versions = await Promise.all([coreBridge.getProfileBase(ProfileRepository.previousPath(id)),
        coreBridge.getProfileBase(ProfileRepository.pathOf(id))]);
      if (ProfileRepository.revisionOf(id) !== this.revision
        || ProfileRepository.fingerprint(ProfileRepository.previous(id)) !== this.previousRevision) {
        throw new Error('订阅已更新，重新打开本页可查看最新差异。');
      }
      const before = ProfileNodeChanges.signatures(versions[0].config);
      const after = ProfileNodeChanges.signatures(versions[1].config);
      const removed = Array.from(before.keys()).filter((name: string): boolean => !after.has(name));
      const added = Array.from(after.keys()).filter((name: string): boolean => !before.has(name));
      const addedBySignature = new Map<string, string[]>();
      const removedCounts = new Map<string, number>();
      for (const name of added) {
        const key = after.get(name) ?? '';
        const group = addedBySignature.get(key) ?? [];
        group.push(name);
        addedBySignature.set(key, group);
      }
      for (const name of removed) {
        const key = before.get(name) ?? '';
        removedCounts.set(key, (removedCounts.get(key) ?? 0) + 1);
      }
      const renamed = new Set<string>();
      const oldNodes = ProfileNodeChanges.nodes(versions[0].config);
      const newNodes = ProfileNodeChanges.nodes(versions[1].config);
      const changed = Array.from(before.keys()).filter((name: string): boolean =>
        after.has(name) && before.get(name) !== after.get(name));
      const rows: HistoryRow[] = [];
      for (const name of removed) {
        const key = before.get(name) ?? '';
        const matches = addedBySignature.get(key) ?? [];
        if (matches.length === 1 && removedCounts.get(key) === 1) {
          rows.push(new HistoryRow('改名', matches[0], name));
          renamed.add(matches[0]);
        } else {
          rows.push(new HistoryRow('移除', name));
        }
      }
      for (const name of added) {
        if (!renamed.has(name)) { rows.push(new HistoryRow('新增', name)); }
      }
      for (const name of changed) {
        rows.push(new HistoryRow(ProfileNodeChanges.describe(oldNodes.get(name), newNodes.get(name)), name));
      }
      const orchestrator = ConnectionOrchestrator.instance();
      const settings = await SettingsService.load();
      const dependencies = ProxyChainPreset.read(settings.proxyChainPresets);
      const selectedChain = ProfileProxyChainStore.load(id);
      const lostChain = dependencies.some((preset: ProxyChainPreset): boolean =>
        (preset.entrySource === id && removed.includes(preset.entry))
        || (preset.exitSource === id && removed.includes(preset.exit)))
        || (selectedChain.enabled && (removed.includes(selectedChain.entry) || removed.includes(selectedChain.exit)));
      if (lostChain) { this.warning = '链式代理引用了已移除或改名的节点。'; }
      if (orchestrator.appliedProfile() === id && removed.includes(orchestrator.currentNodeName())) {
        this.warning += ' 当前线路使用的旧节点已从订阅移除。';
      }
      if (orchestrator.appliedProfile() === id && changed.includes(orchestrator.currentNodeName())) {
        this.warning += ' 当前线路节点参数已变化。';
      }
      this.summary = rows.length === 0 ? '配置内容已变化，静态节点名称保持一致。'
        : '新增 ' + (added.length - renamed.size) + ' · 移除 ' + (removed.length - renamed.size)
          + ' · 改名 ' + renamed.size + ' · 参数变化 ' + changed.length;
      this.rows.replace(rows);
      this.count = rows.length;
      this.ready = true;
    } catch (error) {
      this.summary = (error as Error).message || '配置差异暂不可用';
    }
  }

  private async restore(): Promise<void> {
    if (!this.ready || this.busy) { return; }
    this.busy = true;
    try {
      const response = await promptAction.showDialog({
        title: '回退订阅配置',
        message: '恢复上一份配置。当前版本将成为新的上一版。',
        buttons: [{ text: '取消', color: $r('app.color.ui_text_secondary') },
          { text: '回退', color: $r('app.color.ui_text_blue') }]
      });
      if (response.index !== 1) { return; }
      await SubscriptionService.instance().restorePreviousProfile(this.profileId, this.revision, this.previousRevision);
      const orchestrator = ConnectionOrchestrator.instance();
      const applied = ProfileRepository.currentId() !== this.profileId
        || await orchestrator.ensureProfileApplied('subscription-history-rollback');
      this.notice = applied ? '已恢复上一份配置' : '已恢复上一份配置，当前连接可重连后应用';
      await this.load();
    } catch (error) {
      this.notice = (error as Error).message || '回退未完成，请重试';
    } finally { this.busy = false; }
  }

  build() {
    Column({ space: 12 }) {
      TopNavBar({ title: '更新记录与回退', hasBack: true })
      Column({ space: 8 }) {
        Text(this.summary).fontSize(14).fontColor(Ui.textPrimaryFor(this.themeRevision)).width('100%')
        if (this.warning.length > 0) {
          Text(this.warning).fontSize(13).fontColor(Ui.textSecondaryFor(this.themeRevision)).width('100%')
        }
        if (this.ready) {
          Button(this.busy ? '正在回退…' : '恢复上一份配置').height(42).enabled(!this.busy)
            .onClick((): void => { this.restore(); })
        }
        if (this.notice.length > 0) {
          Text(this.notice).fontSize(13).fontColor(Ui.textSecondaryFor(this.themeRevision)).width('100%')
        }
      }.padding({ left: 18, right: 18 }).width('100%')
      if (this.count > 0) {
        List({ space: 8 }) {
          LazyForEach(this.rows, (row: HistoryRow) => {
            ListItem() {
              Row({ space: 10 }) {
                Text(row.kind).fontSize(12).fontColor(Ui.primaryFor(this.themeRevision))
                Text(row.before.length > 0 ? row.before + ' → ' + row.name : row.name)
                  .layoutWeight(1).fontSize(14).fontColor(Ui.textPrimaryFor(this.themeRevision))
              }.padding(10).width('100%').borderRadius(10).backgroundColor(Ui.surface(this.themeRevision))
            }
          }, (row: HistoryRow): string => row.kind + '/' + row.name)
        }.layoutWeight(1).width('100%').padding({ left: 18, right: 18 })
      }
    }.width('100%').height('100%')
  }
}

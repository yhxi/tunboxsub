import { RouteSwitch } from '../commons/services/RouteSwitch';
import { promptAction } from '@kit.ArkUI';
import { TopNavBar } from '../components/TopNavBar';
import { ProxyChainStatusBadge } from '../components/ProxyChainStatusBadge';
import { ConnectionOrchestrator } from '../commons/services/ConnectionOrchestrator';
import { ConnEvent, ConnEventKind, ConnectionEvents } from '../commons/services/ConnectionEvents';
import { ProfileProxyChain, ProxyChainPreset } from '../commons/services/ProfileProxyChain';
import { ProfileProxyChainStore } from '../commons/services/ProfileProxyChainStore';
import { ProxyChainActivation } from '../commons/services/ProxyChainActivation';
import { SettingsService } from '../commons/services/SettingsService';
import { NodeCountryPolicy } from '../commons/services/PublicIpService';
import { SubscriptionService } from '../commons/services/SubscriptionService';
import { AppSettings } from '../commons/models/AppSettings';
import { ProfileRepository } from '../commons/tunbox/ProfileRepository';
import { coreBridge } from '../core/CoreBridge';
import { TunBoxColors, TunBoxGeometry, TunBoxMotion } from '../theme/TunBoxTokens';
import { TunBoxTextColors } from '../theme/TextColors';

const CHOOSE_NODE = '请选择节点';

class ChainNodeSource {
  id: string;
  name: string;
  nodes: string[];

  constructor(id: string, name: string, nodes: string[]) {
    this.id = id;
    this.name = name;
    this.nodes = nodes;
  }
}

class ChainNodeChoice {
  sourceId: string;
  sourceName: string;
  name: string;
  pinned: boolean;
  searchText: string;

  constructor(source: ChainNodeSource, name: string, pinned: boolean) {
    this.sourceId = source.id;
    this.sourceName = source.name;
    this.name = name;
    this.pinned = pinned;
    this.searchText = (name + ' ' + source.name + ' ' + NodeCountryPolicy.detect(name).code).toLowerCase();
  }

  key(): string { return JSON.stringify([this.sourceId, this.name]); }
}

class ChainNodePickerRows implements IDataSource {
  private items: ChainNodeChoice[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number { return this.items.length; }
  getData(index: number): ChainNodeChoice { return this.items[index]; }
  registerDataChangeListener(listener: DataChangeListener): void { this.listeners.push(listener); }
  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter(item => item !== listener);
  }
  replace(rows: ChainNodeChoice[]): void {
    this.items = rows;
    for (const listener of this.listeners) { listener.onDataReloaded(); }
  }
}

@Entry
@Component
struct ProxyChainPage {
  @StorageLink('theme_revision') themeRevision: number = 0;
  @StorageLink('proxy_chain_latencies') chainLatencies: Record<string, string> = {};
  @State private sources: ChainNodeSource[] = [];
  @State private entrySource: string = '';
  @State private exitSource: string = '';
  @State private entryName: string = '';
  @State private exitName: string = '';
  @State private activeChain: string = '';
  @State private activeEntrySource: string = '';
  @State private activeExitSource: string = '';
  @State private presets: ProxyChainPreset[] = [];
  @State private homePresetKeys: string[] = [];
  @State private activePresetKey: string = '';
  @State private editing: boolean = false;
  @State private editingKey: string = '';
  @State private chainEnabled: boolean = false;
  @State private loading: boolean = true;
  @State private busy: boolean = false;
  @State private applyingChain: boolean = false;
  @State private pendingPresetKey: string = '';
  @State private statusText: string = '';
  @State private testingPresetKey: string = '';
  @State private pickerOpen: boolean = false;
  @State private pickerEntry: boolean = true;
  @State private pickerSource: string = '';
  @State private pickerQuery: string = '';
  @State private pickerMatchCount: number = 0;
  private pickerChoices: ChainNodeChoice[] = [];
  private readonly pickerRows: ChainNodePickerRows = new ChainNodePickerRows();
  private profileId: string = '';
  private connectionToken: number = 0;
  private readonly subscriptions: SubscriptionService = SubscriptionService.instance();
  private readonly orchestrator: ConnectionOrchestrator = ConnectionOrchestrator.instance();

  aboutToAppear(): void {
    this.connectionToken = ConnectionEvents.subscribe((event: ConnEvent): void => {
      if (event.kind === ConnEventKind.STATE || event.kind === ConnEventKind.EXIT) { this.readActive(); }
    });
    this.load();
  }

  aboutToDisappear(): void { ConnectionEvents.unsubscribe(this.connectionToken); }

  private sourceTitle(id: string): string {
    return this.subscriptions.subscriptions.find(sub => sub.id === id)?.name ?? '配置文件已移除';
  }

  private readActive(): void {
    if (this.applyingChain) { return; }
    const exit = this.orchestrator.currentNodeName();
    this.activeChain = this.orchestrator.activeProxyChain(exit);
    this.activePresetKey = this.orchestrator.activeProxyChainKey(exit);
    if (this.activeChain.length > 0) {
      const baseId = this.orchestrator.appliedProfile() || this.profileId;
      this.activeEntrySource = this.sourceTitle(this.orchestrator.activeProxyChainSource(true) || baseId);
      this.activeExitSource = this.sourceTitle(this.orchestrator.activeProxyChainSource(false) || baseId);
      return;
    }
    this.activeEntrySource = '';
    this.activeExitSource = '';
  }

  private async load(): Promise<void> {
    try {
      const context = getContext(this) as Context;
      this.orchestrator.init(context);
      await SettingsService.init(context);
      await this.subscriptions.initForConnection(context);
      const id = ProfileRepository.currentId();
      if (!ProfileRepository.exists(id)) {
        this.statusText = '请先在首页选用一个订阅';
        return;
      }
      this.profileId = id;
      const saved = ProfileProxyChainStore.load(id);
      this.entryName = saved.entry;
      this.exitName = saved.exit;
      this.chainEnabled = saved.enabled;
      const sources: ChainNodeSource[] = [];
      for (const sub of this.subscriptions.subscriptions) {
        if (!ProfileRepository.exists(sub.id)) { continue; }
        try {
          const base = await coreBridge.getProfileBase(ProfileRepository.pathOf(sub.id));
          const names = ProfileProxyChain.choices(base.config);
          if (names.length > 0) { sources.push(new ChainNodeSource(sub.id, sub.name, names)); }
        } catch (_unavailable) {
          continue;
        }
      }
      this.sources = sources;
      const initial = sources.some(source => source.id === id) ? id : sources[0]?.id ?? '';
      this.entrySource = saved.entryProfileId || initial;
      this.exitSource = saved.exitProfileId || initial;
      if (this.exitName.length === 0) {
        const current = this.orchestrator.getCurrentNodeName();
        if (this.namesFor(this.exitSource).includes(current)) { this.exitName = current; }
      }
      if (sources.reduce((total: number, source: ChainNodeSource): number => total + source.nodes.length, 0) < 2) {
        this.statusText = '请先导入至少两个可用节点';
      }
      let settings = await SettingsService.load();
      if (settings.proxyChainPresets.length === 0) {
        const oldPresets: ProxyChainPreset[] = [];
        for (const sub of this.subscriptions.subscriptions) {
          if (!ProfileRepository.exists(sub.id)) { continue; }
          const previous = sub.id === id ? saved : ProfileProxyChainStore.load(sub.id);
          if (previous.entry.length === 0 || previous.exit.length === 0) { continue; }
          const item = new ProxyChainPreset();
          item.entrySource = previous.entryProfileId || sub.id;
          item.exitSource = previous.exitProfileId || sub.id;
          item.entry = previous.entry;
          item.exit = previous.exit;
          oldPresets.push(item);
        }
        const migrated = JSON.stringify(ProxyChainPreset.read(JSON.stringify(oldPresets)));
        await SettingsService.patchSettings((latest: AppSettings): void => {
          if (latest.proxyChainPresets.length === 0) { latest.proxyChainPresets = migrated; }
        });
        await SettingsService.flushNow();
        settings = await SettingsService.load();
      }
      this.presets = ProxyChainPreset.read(settings.proxyChainPresets);
      this.homePresetKeys = settings.homeProxyChainPresetKeys;
      this.preparePickerChoices(settings.pinnedNodeKeys);
      this.readActive();
    } catch (_error) {
      this.statusText = '无法读取当前订阅的节点';
    } finally {
      this.loading = false;
    }
  }

  private async applyChain(turnOn: boolean, selectedPreset: ProxyChainPreset | null = null): Promise<void> {
    if (this.loading || this.busy || this.profileId.length === 0) { return; }
    const id = this.profileId;
    this.busy = true;
    this.applyingChain = true;
    this.pendingPresetKey = selectedPreset?.key() ?? this.activePresetKey;
    this.statusText = turnOn ? '正在启用链式代理…' : '正在停用链式代理…';
    try {
      if (ProfileRepository.currentId() !== id) { throw new Error('当前订阅已切换，请重新打开链式代理'); }
      if (turnOn) {
        if (selectedPreset === null) { throw new Error('请先选择链路'); }
        await ProxyChainActivation.enable(selectedPreset, id, this.subscriptions, this.orchestrator);
        this.statusText = '';
      } else {
        const connected = await RouteSwitch.run('普通节点', id, this.subscriptions, this.orchestrator, async attempt => {
          await ProxyChainActivation.clear(id);
          if (!attempt.connected) { return; }
          const node = await this.subscriptions.resolveConnectionTarget();
          attempt.assertCurrent();
          if (node === null || !await this.orchestrator.reconnectWithNode(node, this.subscriptions, 'proxy-chain-disabled')) {
            throw new Error('链式代理未能停用');
          }
        });
        this.statusText = connected ? '已切回普通节点' : '链式代理已停用';
      }
    } catch (error) {
      this.statusText = (error as Error).message || '应用链式代理失败，请重试';
    } finally {
      this.chainEnabled = ProfileProxyChainStore.load(id).enabled;
      this.applyingChain = false;
      this.readActive();
      this.pendingPresetKey = '';
      this.busy = false;
    }
  }

  private namesFor(id: string): string[] {
    return this.sources.find(source => source.id === id)?.nodes ?? [];
  }

  private selectedSource(isEntry: boolean): string {
    return isEntry ? this.entrySource : this.exitSource;
  }

  private selectedChainNode(isEntry: boolean): string {
    return isEntry ? this.entryName : this.exitName;
  }

  private preparePickerChoices(pinnedKeys: string[]): void {
    const keys = new Set<string>(pinnedKeys);
    const pinned: ChainNodeChoice[] = [];
    const others: ChainNodeChoice[] = [];
    for (const source of this.sources) {
      for (const name of source.nodes) {
        const choice = new ChainNodeChoice(source, name, keys.has(JSON.stringify([source.id, name])));
        if (choice.pinned) { pinned.push(choice); } else { others.push(choice); }
      }
    }
    this.pickerChoices = pinned.concat(others);
  }

  private updatePickerRows(): void {
    const terms = this.pickerQuery.trim().toLowerCase().split(/\s+/);
    const rows = this.pickerChoices.filter((item: ChainNodeChoice): boolean =>
      (this.pickerSource.length === 0 || this.pickerSource === item.sourceId)
        && terms.every(term => item.searchText.includes(term)));
    this.pickerMatchCount = rows.length;
    this.pickerRows.replace(rows);
  }

  private openNodePicker(isEntry: boolean): void {
    if (this.busy) { return; }
    this.pickerEntry = isEntry;
    this.pickerSource = '';
    this.pickerQuery = '';
    this.updatePickerRows();
    this.pickerOpen = true;
  }

  private chooseNode(choice: ChainNodeChoice): void {
    if (this.isOppositeNode(choice)) { return; }
    if (this.pickerEntry) {
      this.entrySource = choice.sourceId;
      this.entryName = choice.name;
    } else {
      this.exitSource = choice.sourceId;
      this.exitName = choice.name;
    }
    this.pickerOpen = false;
  }

  private isOppositeNode(choice: ChainNodeChoice): boolean {
    return this.selectedSource(!this.pickerEntry) === choice.sourceId
      && this.selectedChainNode(!this.pickerEntry) === choice.name;
  }

  private pickerSourceOptions(): SelectOption[] {
    const all: SelectOption[] = [{ value: '全部配置' }];
    return all.concat(this.sources.map((source): SelectOption => ({ value: source.name })));
  }

  onBackPress(): boolean {
    if (!this.pickerOpen) { return false; }
    this.pickerOpen = false;
    return true;
  }

  private usePreset(preset: ProxyChainPreset): void {
    this.entrySource = preset.entrySource;
    this.exitSource = preset.exitSource;
    this.entryName = preset.entry;
    this.exitName = preset.exit;
  }

  private openEditor(preset: ProxyChainPreset | null = null): void {
    if (this.busy) { return; }
    const first = this.namesFor(this.profileId).length > 0 ? this.profileId : this.sources[0]?.id ?? '';
    const draft = preset ?? new ProxyChainPreset();
    if (preset === null) {
      draft.entrySource = first;
      draft.exitSource = first;
    }
    this.usePreset(draft);
    this.editingKey = preset?.key() ?? '';
    this.editing = true;
    this.statusText = '';
  }

  private available(preset: ProxyChainPreset): boolean {
    return this.namesFor(preset.entrySource).includes(preset.entry)
      && this.namesFor(preset.exitSource).includes(preset.exit);
  }

  private async enablePreset(preset: ProxyChainPreset): Promise<void> {
    if (this.busy) { return; }
    if (preset.key() === this.activePresetKey) { return; }
    if (!this.available(preset)) {
      this.statusText = '这条链路有节点不可用，请编辑后再启用';
      return;
    }
    this.usePreset(preset);
    await this.applyChain(true, preset);
  }

  private async testPreset(preset: ProxyChainPreset): Promise<void> {
    if (this.busy || this.testingPresetKey.length > 0 || !this.available(preset)) { return; }
    const key = preset.key();
    this.testingPresetKey = key;
    this.statusText = '';
    let label = '未测得';
    try {
      label = await ProxyChainActivation.compareLatency(getContext(this) as Context, preset, this.profileId, this.orchestrator);
    } catch (error) {
      this.statusText = (error as Error).message || '测速通道未就绪，请稍后重试';
    } finally {
      const readings: Record<string, string> = {};
      for (const item of Object.keys(this.chainLatencies)) { readings[item] = this.chainLatencies[item]; }
      readings[key] = label;
      this.chainLatencies = readings;
      this.testingPresetKey = '';
    }
  }

  private async reloadPresets(): Promise<void> {
    await SettingsService.flushNow();
    const settings = await SettingsService.load();
    this.presets = ProxyChainPreset.read(settings.proxyChainPresets);
    this.homePresetKeys = settings.homeProxyChainPresetKeys;
    const revision = AppStorage.get<number>('proxy_chain_presets_revision') ?? 0;
    AppStorage.setOrCreate('proxy_chain_presets_revision', revision + 1);
  }

  private async savePreset(): Promise<void> {
    if (this.busy) { return; }
    const preset = new ProxyChainPreset();
    preset.entrySource = this.entrySource;
    preset.exitSource = this.exitSource;
    preset.entry = this.entryName;
    preset.exit = this.exitName;
    if (!this.available(preset) || (preset.entrySource === preset.exitSource && preset.entry === preset.exit)) {
      this.statusText = '请选择两个不同的可用节点';
      return;
    }
    this.busy = true;
    const oldKey = this.editingKey;
    const key = preset.key();
    let duplicate = false;
    try {
      await SettingsService.patchSettings((settings: AppSettings): void => {
        const list = ProxyChainPreset.read(settings.proxyChainPresets);
        if (list.some(item => item.key() === key && item.key() !== oldKey)) {
          duplicate = true;
          return;
        }
        const index = list.findIndex(item => item.key() === oldKey);
        if (index < 0) { list.push(preset); } else { list[index] = preset; }
        settings.proxyChainPresets = JSON.stringify(list);
        if (oldKey.length > 0) {
          settings.homeProxyChainPresetKeys = settings.homeProxyChainPresetKeys.map(
            (item: string): string => item === oldKey ? key : item);
        }
      });
      if (duplicate) { this.statusText = '这条链路已在列表中'; return; }
      await this.reloadPresets();
      this.editing = false;
      this.statusText = '链路已保存';
    } catch (_error) {
      this.statusText = '保存失败，请重试';
    } finally {
      this.busy = false;
    }
  }

  private async toggleHomePreset(preset: ProxyChainPreset): Promise<void> {
    if (this.busy) { return; }
    this.busy = true;
    try {
      const key = preset.key();
      await SettingsService.patchSettings((settings: AppSettings): void => {
        const keys = settings.homeProxyChainPresetKeys;
        settings.homeProxyChainPresetKeys = keys.includes(key)
          ? keys.filter((item: string): boolean => item !== key) : keys.concat([key]);
      });
      await this.reloadPresets();
    } catch (_error) {
      this.statusText = '首页显示设置保存失败，请重试';
    } finally {
      this.busy = false;
    }
  }

  private async removePreset(preset: ProxyChainPreset): Promise<void> {
    try {
      const answer = await promptAction.showDialog({
        title: '删除链路',
        message: preset.entry + ' → ' + preset.exit,
        buttons: [{ text: '取消', color: $r('app.color.ui_text_secondary') }, { text: '删除', color: '#C62828' }]
      });
      if (answer.index !== 1) { return; }
      const key = preset.key();
      await SettingsService.patchSettings((settings: AppSettings): void => {
        settings.proxyChainPresets = JSON.stringify(ProxyChainPreset.read(settings.proxyChainPresets)
          .filter(item => item.key() !== key));
        settings.homeProxyChainPresetKeys = settings.homeProxyChainPresetKeys.filter(item => item !== key);
      });
      await this.reloadPresets();
    } catch (_error) {}
  }

  @Builder
  NodeField(title: string, isEntry: boolean) {
    Column({ space: 9 }) {
      Row({ space: 8 }) {
        Circle({ width: 9, height: 9 }).fill(isEntry
          ? TunBoxColors.primaryFor(this.themeRevision) : TunBoxColors.success)
        Text(title).fontSize(15).fontWeight(FontWeight.Medium)
          .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
      }.width('100%')
      Button({ type: ButtonType.Normal }) {
        Row({ space: 10 }) {
          Column({ space: 3 }) {
            Text(this.selectedChainNode(isEntry) || CHOOSE_NODE)
              .width('100%').fontSize(14).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
            if (this.selectedChainNode(isEntry).length > 0) {
              Text(this.sourceTitle(this.selectedSource(isEntry))).width('100%').fontSize(11)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
            }
          }.layoutWeight(1)
          Image($r('app.media.ic_chevron_down')).width(14).height(14)
            .fillColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        }.width('100%')
      }.width('100%').constraintSize({ minHeight: 46 }).padding({ left: 12, right: 12 })
        .backgroundColor(TunBoxColors.surfaceSubtle(this.themeRevision))
        .enabled(!this.busy && this.sources.length > 0)
        .onClick((): void => { this.openNodePicker(isEntry); })
    }.width('100%').padding(14).borderRadius(16)
      .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
      .border({ width: 1, color: TunBoxColors.cardBorder(this.themeRevision) })
  }

  @Builder
  RouteHop(label: string, name: string, source: string) {
    Row({ space: 10 }) {
      Text(label).width(28).fontSize(12).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      Column({ space: 3 }) {
        Text(name).fontSize(15).fontWeight(FontWeight.Medium).width('100%')
          .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(source).fontSize(11).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }.layoutWeight(1)
    }.width('100%').height(43)
  }

  @Builder
  PresetCard(preset: ProxyChainPreset) {
    Column({ space: 9 }) {
      Row({ space: 7 }) {
        ProxyChainStatusBadge({ active: preset.key() === this.activePresetKey, pending: preset.key() === this.pendingPresetKey })
        if (this.homePresetKeys.includes(preset.key())) {
          Text('首页快捷入口').fontSize(11).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        }
        Blank()
        Button('⋯', { type: ButtonType.Normal }).width(36).height(34).fontSize(22).padding(0)
          .fontColor(TunBoxColors.primaryFor(this.themeRevision)).backgroundColor(Color.Transparent)
          .accessibilityText('链路操作')
          .enabled(!this.busy)
          .bindMenu([
            { value: '编辑', action: (): void => { this.openEditor(preset); } },
            { value: this.homePresetKeys.includes(preset.key()) ? '从首页移除' : '显示到首页',
              action: (): void => { this.toggleHomePreset(preset); } },
            { value: '删除', action: (): void => { this.removePreset(preset); } }
          ])
      }.width('100%')
      Row({ space: 12 }) {
        Column() {
          Circle({ width: 9, height: 9 }).fill(TunBoxColors.primaryFor(this.themeRevision))
          Column().width(2).height(40).backgroundColor(TunBoxColors.primaryLightFor(this.themeRevision))
          Circle({ width: 9, height: 9 }).fill(TunBoxColors.success)
        }.width(14)
        Column({ space: 6 }) {
          this.RouteHop('入口', preset.entry, this.sourceTitle(preset.entrySource))
          this.RouteHop('出口', preset.exit, this.sourceTitle(preset.exitSource))
        }.layoutWeight(1)
      }.width('100%').padding(10).borderRadius(12)
        .backgroundColor(TunBoxColors.surfaceSubtle(this.themeRevision))
      Row({ space: 8 }) {
        if (!this.available(preset)) {
          Text('节点不可用').fontSize(12).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        } else if (this.chainLatencies[preset.key()] && this.testingPresetKey !== preset.key()) {
          Text('上次测速 ' + this.chainLatencies[preset.key()]).fontSize(13)
            .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        }
        Blank()
        Button(this.testingPresetKey === preset.key() ? '对比测速中…' : '对比测速')
          .height(32).fontSize(12)
          .fontColor(TunBoxColors.primaryFor(this.themeRevision))
          .backgroundColor(TunBoxColors.surfaceSubtle(this.themeRevision))
          .enabled(!this.busy && this.testingPresetKey.length === 0 && this.available(preset))
          .onClick((): void => { this.testPreset(preset); })
        Button(preset.key() === this.pendingPresetKey ? '切换中' : preset.key() === this.activePresetKey ? '已启用' : '启用')
          .height(32).constraintSize({ minWidth: 64 }).fontSize(12)
          .backgroundColor(preset.key() === this.activePresetKey
            ? TunBoxColors.surfaceSubtle(this.themeRevision) : TunBoxColors.primaryFor(this.themeRevision))
          .fontColor(preset.key() === this.activePresetKey
            ? TunBoxTextColors.secondaryFor(this.themeRevision) : TunBoxColors.textOnPrimaryFor(this.themeRevision))
          .animation(TunBoxMotion.stateChange())
          .clickEffect(TunBoxMotion.pressControl())
          .enabled(!this.busy && preset.key() !== this.activePresetKey && this.available(preset))
          .onClick((): void => { this.enablePreset(preset); })
      }.width('100%')
    }.width('100%').padding(13).borderRadius(18)
      .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
      .border({ width: 1, color: preset.key() === this.pendingPresetKey ? TunBoxColors.primaryFor(this.themeRevision)
        : preset.key() === this.activePresetKey
        ? TunBoxColors.successBorder : TunBoxColors.cardBorder(this.themeRevision) })
      .animation(TunBoxMotion.stateChange())
  }

  @Builder
  NodePicker() {
    Column({ space: 10 }) {
      TopNavBar({ title: this.pickerEntry ? '选择入口节点' : '选择出口节点', hasBack: true,
        onBack: (): void => { this.pickerOpen = false; } })
      Column({ space: 10 }) {
        TextInput({ text: this.pickerQuery, placeholder: '搜索节点名、地区或配置' })
          .width('100%').height(42).fontSize(14)
          .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
          .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
          .onChange((value: string): void => { this.pickerQuery = value; this.updatePickerRows(); })
        Row({ space: 8 }) {
          Select(this.pickerSourceOptions())
            .selected(this.pickerSource.length > 0
              ? this.sources.findIndex(source => source.id === this.pickerSource) + 1 : 0)
            .value(this.pickerSource.length > 0 ? this.sourceTitle(this.pickerSource) : '全部配置')
            .onSelect((index: number): void => {
              this.pickerSource = index > 0 ? this.sources[index - 1]?.id ?? '' : '';
              this.updatePickerRows();
            })
          Blank()
          Text(String(this.pickerMatchCount) + ' 个节点').fontSize(12)
            .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        }.width('100%')
        if (this.pickerMatchCount === 0) {
          Text('没有符合条件的节点').width('100%').fontSize(13).padding({ top: 20 })
            .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision)).textAlign(TextAlign.Center)
        } else {
          List({ space: 7 }) {
            LazyForEach(this.pickerRows, (choice: ChainNodeChoice) => {
              ListItem() { this.NodePickerRow(choice) }
            }, (choice: ChainNodeChoice): string => choice.key())
          }.layoutWeight(1).width('100%').scrollBar(BarState.Auto)
        }
      }.padding({ left: TunBoxGeometry.pagePadding, right: TunBoxGeometry.pagePadding, bottom: 12 })
        .width('100%').layoutWeight(1)
    }.width('100%').layoutWeight(1)
  }

  @Builder
  NodePickerRow(choice: ChainNodeChoice) {
    Row({ space: 8 }) {
      Column({ space: 4 }) {
        Text(choice.name).fontSize(14).fontWeight(FontWeight.Medium).width('100%')
          .fontColor(TunBoxTextColors.primaryFor(this.themeRevision)).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(choice.sourceName).fontSize(11).width('100%').maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      }.layoutWeight(1)
      if (this.isOppositeNode(choice)) {
        Text(this.pickerEntry ? '已选为出口' : '已选为入口').fontSize(11)
          .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      } else if (choice.pinned) {
        Text('置顶').fontSize(11).fontColor(TunBoxColors.primaryFor(this.themeRevision))
      }
    }.width('100%').padding(11).borderRadius(13)
      .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
      .enabled(!this.isOppositeNode(choice))
      .onClick((): void => { this.chooseNode(choice); })
  }

  @Builder
  ChainEditor() {
      TopNavBar({ title: '链式代理', hasBack: true })
      Scroll() {
        Column({ space: 14 }) {
          if (!this.editing && this.activeChain.length > 0
            && !this.presets.some(preset => preset.key() === this.activePresetKey)) {
            Column({ space: 4 }) {
              Row({ space: 8 }) {
                Text('当前链路').fontSize(13).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
                Blank()
                ProxyChainStatusBadge({ active: true, pending: this.applyingChain && this.pendingPresetKey === this.activePresetKey })
              }.width('100%')
              Text(this.activeChain).fontSize(15).fontWeight(FontWeight.Medium).width('100%')
                .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
              if (this.activeEntrySource.length > 0) {
                Text(this.activeEntrySource + ' → ' + this.activeExitSource).fontSize(12).width('100%')
                  .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
              }
            }.width('100%').padding(14).borderRadius(TunBoxGeometry.cardRadius)
              .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
          }
          if (!this.loading && this.profileId.length > 0 && this.editing) {
            Text(this.editingKey.length > 0 ? '编辑链路' : '新建链路').width('100%')
              .fontSize(19).fontWeight(FontWeight.Bold).fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
            this.NodeField('入口节点', true)
            Image($r('app.media.ic_chevron_down')).width(16).height(16)
              .fillColor(TunBoxColors.primaryFor(this.themeRevision))
            this.NodeField('出口节点', false)
            Row({ space: 8 }) {
              Button('取消').layoutWeight(1).height(42).enabled(!this.busy)
                .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
                .fontColor(TunBoxColors.primaryFor(this.themeRevision))
                .onClick((): void => { this.editing = false; this.statusText = ''; })
              Button(this.busy ? '正在保存…' : '保存链路')
                .layoutWeight(1).height(42).backgroundColor(TunBoxColors.primaryFor(this.themeRevision))
                .enabled(!this.busy && (this.entrySource !== this.exitSource || this.entryName !== this.exitName)
                  && this.namesFor(this.entrySource).includes(this.entryName)
                  && this.namesFor(this.exitSource).includes(this.exitName))
                .onClick((): void => { this.savePreset(); })
            }.width('100%')
          } else if (!this.loading && this.profileId.length > 0) {
            Row({ space: 8 }) {
              Text('已保存的链路').layoutWeight(1).fontSize(19).fontWeight(FontWeight.Bold)
                .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
              Button() {
                Row({ space: 5 }) {
                  Image($r('app.media.ic_plus')).width(14).height(14)
                    .fillColor(TunBoxColors.textOnPrimaryFor(this.themeRevision))
                  Text('新建链路').fontSize(12).fontColor(TunBoxColors.textOnPrimaryFor(this.themeRevision))
                }
              }.height(34).padding({ left: 10, right: 10 }).enabled(!this.busy && this.sources.length > 0)
                .backgroundColor(TunBoxColors.primaryFor(this.themeRevision))
                .accessibilityText('新建链路')
                .onClick((): void => { this.openEditor(); })
            }.width('100%')
            ForEach(this.presets, (preset: ProxyChainPreset) => {
              this.PresetCard(preset)
            }, (preset: ProxyChainPreset): string => preset.key())
            if (this.presets.length === 0) {
              Text('还没有保存的链路').width('100%').fontSize(13)
                .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
            }
            if (this.chainEnabled) {
              Button('停用链式代理').height(36).enabled(!this.busy)
                .backgroundColor(Color.Transparent).fontColor(TunBoxColors.primaryFor(this.themeRevision))
                .onClick((): void => { this.applyChain(false); })
            }
          }
          if (this.loading || this.statusText.length > 0) {
            Text(this.loading ? '正在读取节点…' : this.statusText).fontSize(13).width('100%')
              .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
          }
        }
        .width('100%')
        .padding({ left: TunBoxGeometry.pagePadding, right: TunBoxGeometry.pagePadding, top: 12, bottom: 16 })
      }.width('100%').layoutWeight(1).align(Alignment.Top)
  }

  build() {
    Column() {
      if (this.pickerOpen) {
        this.NodePicker()
      } else {
        this.ChainEditor()
      }
    }
    .width('100%').height('100%')
    .linearGradient({ angle: 180, colors: [[TunBoxColors.bgGradientStart(this.themeRevision), 0],
      [TunBoxColors.bgGradientEnd(this.themeRevision), 1]] })
  }
}

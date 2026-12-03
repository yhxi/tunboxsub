import { promptAction } from '@kit.ArkUI';
import { TopNavBar } from '../components/TopNavBar';
import { AppSettings, FeatureModulePresetRule, FeatureModuleSetting } from '../commons/models/AppSettings';
import { FeatureModule, FeatureModules } from '../commons/services/FeatureModules';
import { ActiveRuleInspector } from '../commons/services/ActiveRuleInspector';
import { ConnState, ConnectionOrchestrator } from '../commons/services/ConnectionOrchestrator';
import { FeatureRuleApply } from '../commons/services/FeatureRuleApply';
import { FeatureModuleWorkspace, ModuleDiagnosis, ModuleDomainMatch, ModuleImportParams, ModuleUpdate } from '../commons/services/FeatureModuleWorkspace';
import { GitHubAdRuleImport } from '../commons/services/GitHubAdRuleImport';
import { SettingsService } from '../commons/services/SettingsService';
import { TunBoxColors, TunBoxGeometry } from '../theme/TunBoxTokens';
import { TunBoxTextColors } from '../theme/TextColors';

const DOMAINS_PER_PAGE = 40;

@Entry
@Component
struct FeatureModulesPage {
  @StorageLink('theme_revision') themeRevision: number = 0;
  @StorageLink('feature_rule_apply_status') private applyStatus: string = '';
  @State private modules: Record<string, FeatureModuleSetting> = {};
  @State private activeId: string = '';
  @State private ready: boolean = false;
  @State private busy: boolean = false;
  @State private pendingWrite: boolean = false;
  @State private notice: string = '';
  @State private domainQuery: string = '';
  @State private domainPage: number = 0;
  @State private moduleSearch: string = '';
  @State private moduleFilter: number = 0;
  @State private runtimeConnected: boolean = false;
  @State private runtimeMode: string = '';
  @State private liveDiagnosis: string = '';
  private diagnosisRevision: number = 0;
  @State private runtimeConfig: number = -1;
  private readonly orchestrator: ConnectionOrchestrator = ConnectionOrchestrator.instance();
  private readonly connectionListener: () => void = (): void => { this.syncConnection(); };
  @State private enabledCount: number = 0;
  @State private ruleCount: number = 0;
  @State private sourceCount: number = 0;
  @State private currentMode: string = '';
  @State private diagnosisOpen: boolean = false;
  @State private domainInput: string = '';
  @State private diagnosis: ModuleDiagnosis | null = null;
  @State private diagnosisPage: number = 0;
  @State private updateRows: ModuleUpdate[] = [];
  @State private selectedUpdateId: string = '';
  @State private updatePage: number = 0;
  @State private checking: boolean = false;
  @State private checked: number = 0;
  @State private checkTotal: number = 0;
  @State private cancelChecks: boolean = false;
  private pendingRuntimeApply: boolean = false;

  onPageShow(): void {
    this.orchestrator.addListener(this.connectionListener);
    this.syncConnection();
    if (!this.busy) { this.load(); }
  }

  private openAdLogs(): void {
    this.getUIContext().getRouter().pushUrl({ url: 'pages/AdLogsPage', params: { startAutoCapture: 'yes' } })
      .catch((): void => { this.notice = '无法打开广告日志，请重试。'; });
  }

  private openModuleRetest(moduleId: string): void {
    this.getUIContext().getRouter().pushUrl({ url: 'pages/AdLogsPage', params: { verifyModuleId: moduleId } })
      .catch((): void => { this.notice = '无法打开拦截复测，请重试。'; });
  }

  onPageHide(): void {
    this.cancelChecks = true;
    this.orchestrator.removeListener(this.connectionListener);
    this.diagnosisRevision++;
    this.liveDiagnosis = '';
  }

  private syncConnection(): void {
    const connected = this.orchestrator.state === ConnState.CONNECTED;
    const mode = connected ? this.orchestrator.currentProxyMode(this.currentMode) : this.currentMode;
    const config = connected ? this.orchestrator.kernelConfigSeq() : -1;
    if (connected === this.runtimeConnected && mode === this.runtimeMode && config === this.runtimeConfig) { return; }
    this.runtimeConnected = connected;
    this.runtimeMode = mode;
    this.runtimeConfig = config;
    this.liveDiagnosis = '';
    this.diagnosisRevision++;
  }

  private moduleStatus(module: FeatureModule): string {
    if (!this.moduleEnabled(module.id)) { return '已关闭'; }
    if (this.runtimeMode === 'direct' || this.runtimeMode === 'global') { return '开关已开启 · 当前模式不生效'; }
    if (FeatureModules.effectiveRules(module, this.modules[module.id]).length === 0) { return '开关已开启 · 无可用规则'; }
    if (!this.runtimeConnected) { return '已开启 · 连接后生效'; }
    if (this.applyStatus === 'applied' && FeatureRuleApply.confirmed(this.runtimeConfig)) { return '已应用到当前 VPN'; }
    if (this.applyStatus === 'applying' || this.applyStatus === 'saving') { return '正在应用'; }
    return this.applyStatus === 'pending' || this.applyStatus === 'unsaved' ? '已开启 · 应用未确认' : '已开启 · 可检测规则';
  }

  private matchesModuleFilter(module: FeatureModule): boolean {
    if (this.moduleFilter === 1) { return this.moduleEnabled(module.id); }
    if (this.moduleFilter === 2) { return this.modules[module.id]?.origin === 'capture'; }
    if (this.moduleFilter === 3) { return this.sourceUrl(module.id).length > 0; }
    return true;
  }

  private openEditor(mode: string, moduleId: string = ''): void {
    const params = new ModuleImportParams();
    params.mode = mode;
    params.moduleId = moduleId;
    this.getUIContext().getRouter().pushUrl({ url: 'pages/FeatureModuleImportPage', params: params })
      .catch((): void => { this.notice = '无法打开模块编辑器，请重试。'; });
  }

  private async load(): Promise<void> {
    try {
      await SettingsService.init(getContext(this) as Context);
      this.applySettings(await SettingsService.load());
      const captured = AppStorage.get<string>('captured_feature_module_id') ?? '';
      if (captured.length > 0 && this.modules[captured] !== undefined) {
        AppStorage.setOrCreate('captured_feature_module_id', '');
        this.moduleFilter = 0;
        this.moduleSearch = '';
        this.domainQuery = '';
        this.domainPage = 0;
        this.activeId = captured;
      }
      this.ready = true;
    } catch (_error) {
      this.notice = '无法读取模块设置，请重试。';
    }
  }

  private applySettings(settings: AppSettings): void {
    this.modules = settings.featureModules;
    this.currentMode = settings.proxyMode;
    this.syncConnection();
    const emitted = new Set<string>();
    let enabled = 0;
    let remote = 0;
    for (const module of FeatureModules.list(this.modules)) {
      const state = this.modules[module.id];
      if (!state) { continue; }
      if (GitHubAdRuleImport.rawUrl(state.sourceUrl).length > 0) { remote++; }
      if (state.enabled) {
        enabled++;
        for (const rule of FeatureModules.effectiveRules(module, state)) { emitted.add(FeatureModuleWorkspace.key(rule)); }
      }
    }
    this.enabledCount = enabled;
    this.sourceCount = remote;
    this.ruleCount = emitted.size;
    if (this.diagnosis !== null) { this.diagnosis = FeatureModuleWorkspace.diagnose(this.domainInput, settings); }
  }

  private visibleModules(): FeatureModule[] {
    const query = this.moduleSearch.trim().toLowerCase();
    const visible = FeatureModules.list(this.modules).filter((item: FeatureModule): boolean =>
      this.matchesModuleFilter(item) && (query.length === 0
        || (item.title + ' ' + (this.modules[item.id]?.description ?? '') + ' ' + this.sourceLabel(item)).toLowerCase().includes(query)));
    return visible.filter((item: FeatureModule): boolean => !item.generated)
      .concat(visible.filter((item: FeatureModule): boolean => item.generated)
        .sort((a: FeatureModule, b: FeatureModule): number =>
          (this.modules[b.id]?.updatedAt ?? 0) - (this.modules[a.id]?.updatedAt ?? 0)));
  }

  private sourceLabel(module: FeatureModule): string {
    if (!module.generated) { return '内置'; }
    if (this.sourceUrl(module.id).length > 0) { return 'GitHub'; }
    switch (this.modules[module.id]?.origin) {
      case 'file': return '本地文件';
      case 'manual': return '自建';
      default: return '广告采集';
    }
  }

  private description(module: FeatureModule): string {
    return this.modules[module.id]?.description || (!module.generated ? '拦截红果短剧的广告域名，保留受保护的播放服务。' : '');
  }

  private versionLabel(module: FeatureModule): string {
    const state = this.modules[module.id];
    const parts: string[] = [];
    if (state?.version) { parts.push('版本 ' + state.version); }
    const stamp = state?.updatedAt ?? 0;
    if (stamp > 0) { parts.push('更新 ' + new Date(stamp).toLocaleDateString() + ' ' + new Date(stamp).toLocaleTimeString()); }
    return parts.join(' · ');
  }

  private retestLabel(module: FeatureModule): string {
    const state = this.modules[module.id];
    if (!state || state.retestAt <= 0) { return ''; }
    const ad = state.retestAd === 1 ? '广告已消失' : state.retestAd === 2 ? '广告仍出现' : '';
    const startup = state.retestStartup === 1 ? '启动正常' : state.retestStartup === 2 ? '启动变慢' : '';
    return ['最近复测 ' + new Date(state.retestAt).toLocaleDateString(), ad, startup]
      .filter((item: string): boolean => item.length > 0).join(' · ');
  }

  private selectModule(id: string): void {
    this.activeId = this.activeId === id ? '' : id;
    this.domainQuery = '';
    this.domainPage = 0;
  }

  private async diagnose(probe: boolean = false): Promise<void> {
    if (!this.ready) { return; }
    const revision = ++this.diagnosisRevision;
    const input = this.domainInput.trim();
    this.liveDiagnosis = probe ? '正在探测实际走向…' : '';
    try {
      const settings = await SettingsService.load();
      if (revision !== this.diagnosisRevision) { return; }
      this.diagnosis = FeatureModuleWorkspace.diagnose(input, settings);
      this.diagnosisPage = 0;
      this.liveDiagnosis = probe ? '正在探测实际走向…' : '正在检查当前 VPN…';
      const live = await ActiveRuleInspector.inspect(input, this.orchestrator);
      if (revision === this.diagnosisRevision) { this.liveDiagnosis = live; }
    } catch (_error) {
      if (revision === this.diagnosisRevision) { this.liveDiagnosis = '无法读取当前 VPN 的规则，请重试。'; }
    }
  }

  private async exportModule(module: FeatureModule): Promise<void> {
    if (this.busy || this.pendingWrite) { return; }
    this.busy = true;
    try {
      const state = this.modules[module.id] ?? new FeatureModuleSetting();
      const body = FeatureModuleWorkspace.pack(module.title, state, this.presets(module), state.domains);
      if (await FeatureModuleWorkspace.saveFile(getContext(this) as Context, module.title, body)) {
        this.notice = '模块文件已导出。';
      }
    } catch (_error) { this.notice = '模块导出失败，请重试。'; }
    finally { this.busy = false; }
  }

  private customDomains(id: string): string[] { return this.modules[id]?.domains ?? []; }
  private matchingDomains(id: string): string[] {
    const term = this.domainQuery.trim().toLowerCase();
    return term.length === 0 ? this.customDomains(id)
      : this.customDomains(id).filter((domain: string): boolean => domain.includes(term));
  }

  private domainPageIndex(id: string): number {
    return Math.min(this.domainPage, Math.max(0, Math.ceil(this.matchingDomains(id).length / DOMAINS_PER_PAGE) - 1));
  }

  private pagedDomains(id: string): string[] {
    const offset = this.domainPageIndex(id) * DOMAINS_PER_PAGE;
    return this.matchingDomains(id).slice(offset, offset + DOMAINS_PER_PAGE);
  }
  private moduleEnabled(id: string): boolean { return this.modules[id]?.enabled === true; }
  private sourceUrl(id: string): string { return this.modules[id]?.sourceUrl ?? ''; }
  private presets(module: FeatureModule): FeatureModulePresetRule[] {
    return FeatureModules.presetRules(module, this.modules[module.id]?.presetRules ?? null);
  }

  private activePresetCount(module: FeatureModule): number {
    return this.presets(module).filter((rule: FeatureModulePresetRule): boolean =>
      rule.enabled && !FeatureModules.protectsRule(rule.domain, rule.suffix)).length;
  }

  private async save(module: FeatureModule, enabled: boolean | null, remove: string = '',
    deleteModule: boolean = false, fastDnsReject: boolean | null = null): Promise<boolean> {
    if (!this.ready || this.busy || this.pendingWrite) { return false; }
    this.busy = true;
    this.notice = '正在保存…';
    let runtimeChanged = false;
    try {
      await SettingsService.patchSettings((current: AppSettings): boolean => {
        const before = current.featureModules[module.id] ?? new FeatureModuleSetting();
        if (fastDnsReject !== null && (!module.generated || before.origin !== 'capture')) { return false; }
        if (deleteModule) {
          runtimeChanged = before.enabled;
          const remaining: Record<string, FeatureModuleSetting> = {};
          for (const id of Object.keys(current.featureModules)) {
            if (id !== module.id) { remaining[id] = current.featureModules[id]; }
          }
          current.featureModules = remaining;
          return true;
        }
        const oldEnabled = before.enabled;
        const oldDomains = before.domains.join('\n');
        const oldFastDnsReject = before.fastDnsReject;
        before.enabled = enabled ?? before.enabled;
        before.fastDnsReject = fastDnsReject ?? before.fastDnsReject;
        before.domains = before.domains.filter((domain: string): boolean => domain !== remove);
        if (module.generated && FeatureModules.effectiveRules(module, before).length === 0) { before.enabled = false; }
        runtimeChanged = oldEnabled !== before.enabled || (before.enabled &&
          (oldDomains !== before.domains.join('\n') || oldFastDnsReject !== before.fastDnsReject));
        before.updatedAt = Date.now();
        current.featureModules[module.id] = before;
        return true;
      });
      this.pendingWrite = true;
      this.pendingRuntimeApply = runtimeChanged;
      await this.finishSave();
      return true;
    } catch (_error) {
      this.notice = this.pendingWrite ? '写入未确认，可在此页重试保存。' : '保存未完成，请重试。';
      return false;
    } finally {
      this.busy = false;
    }
  }

  private async finishSave(): Promise<void> {
    const result = await FeatureRuleApply.save(this.pendingRuntimeApply, 'feature-modules');
    this.syncConnection();
    if (!result.persisted) { throw new Error(result.message); }
    const settings = await SettingsService.load();
    this.applySettings(settings);
    this.pendingWrite = false;
    this.notice = result.message;
    this.pendingRuntimeApply = false;
  }

  private async retrySave(): Promise<void> {
    if (this.busy || !this.pendingWrite) { return; }
    this.busy = true;
    try { await this.finishSave(); }
    catch (_error) { this.notice = '写入未确认，可在此页重试保存。'; }
    finally { this.busy = false; }
  }

  private async reapply(): Promise<void> {
    if (this.busy || !this.ready) { return; }
    this.busy = true;
    try {
      this.notice = '正在更新 VPN 规则…';
      this.notice = (await FeatureRuleApply.save(true, 'feature-modules')).message;
    } finally {
      this.busy = false;
    }
  }

  private async checkUpdates(id: string = ''): Promise<void> {
    if (this.busy || this.pendingWrite || !this.ready) { return; }
    const queue = FeatureModules.list(this.modules).filter((item: FeatureModule): boolean =>
      (id.length === 0 || item.id === id) && GitHubAdRuleImport.rawUrl(this.sourceUrl(item.id)).length > 0);
    if (queue.length === 0) { this.notice = '没有可检查的 GitHub 模块。'; return; }
    this.busy = true;
    this.checking = true;
    this.cancelChecks = false;
    this.checkTotal = queue.length;
    this.checked = 0;
    this.updateRows = id.length === 0 ? [] : this.updateRows.filter((row: ModuleUpdate): boolean => row.id !== id);
    this.selectedUpdateId = '';
    this.notice = '';
    try {
      for (const module of queue) {
        if (this.cancelChecks) { break; }
        const state = this.modules[module.id];
        let row = new ModuleUpdate();
        try {
          const source = GitHubAdRuleImport.rawUrl(state.sourceUrl);
          const draft = FeatureModuleWorkspace.github(await GitHubAdRuleImport.download(source));
          row = FeatureModuleWorkspace.diff(module, state, draft.rules);
        } catch (error) {
          row.id = module.id;
          row.title = module.title;
          row.state = 'error';
          row.message = (error as Error).message || '读取失败';
        }
        this.checked++;
        this.updateRows = this.updateRows.concat(row);
        if (id.length > 0 && row.state === 'review') { this.selectUpdate(row.id); }
      }
      this.notice = this.cancelChecks ? '已结束本次检查。' : '';
    } finally {
      this.checking = false;
      this.busy = false;
    }
  }

  private selectUpdate(id: string): void {
    this.selectedUpdateId = this.selectedUpdateId === id ? '' : id;
    this.updatePage = 0;
  }

  private reviewCount(): number {
    return this.updateRows.filter((row: ModuleUpdate): boolean => row.state === 'review').length;
  }

  private async applyUpdates(id: string = ''): Promise<void> {
    if (this.busy || this.pendingWrite) { return; }
    const drafts = this.updateRows.filter((row: ModuleUpdate): boolean =>
      row.state === 'review' && (id.length === 0 || row.id === id));
    if (drafts.length === 0) { return; }
    this.busy = true;
    try {
      if (id.length === 0) {
        const reply = await promptAction.showDialog({
          title: '应用 ' + drafts.length + ' 个模块的变化',
          message: '已有规则沿用开关，新增规则默认关闭。未修改的模块会一次保存和应用。',
          buttons: [{ text: '取消', color: $r('app.color.ui_text_secondary') },
            { text: '应用变更', color: $r('app.color.ui_text_blue') }]
        });
        if (reply.index !== 1) { return; }
      }
      const changed = new Set<string>();
      const stale = new Set<string>();
      let runtimeChanged = false;
      await SettingsService.patchSettings((settings: AppSettings): boolean => {
        const definitions = FeatureModules.list(settings.featureModules);
        for (const draft of drafts) {
          const current = settings.featureModules[draft.id];
          const definition = definitions.find((module: FeatureModule): boolean => module.id === draft.id);
          if (!current || !definition || JSON.stringify(current) !== draft.base) { stale.add(draft.id); continue; }
          runtimeChanged = runtimeChanged || (current.enabled && draft.changes.length > 0);
          current.presetRules = draft.rules;
          current.sourceRuleKeys = draft.sourceRuleKeys;
          current.updatedAt = Date.now();
          if (FeatureModules.effectiveRules(definition, current).length === 0) { current.enabled = false; }
          changed.add(draft.id);
        }
        return changed.size > 0;
      });
      // Replace the completed rows so the ArkUI list also refreshes changed statuses.
      this.updateRows = this.updateRows.map((entry: ModuleUpdate): ModuleUpdate => {
        if (!changed.has(entry.id) && !stale.has(entry.id)) { return entry; }
        const row = new ModuleUpdate();
        row.id = entry.id;
        row.title = entry.title;
        row.state = stale.has(entry.id) ? 'stale' : 'applied';
        row.message = stale.has(entry.id) ? '已在别处修改，请重新检查' : '变更已写入';
        return row;
      });
      this.selectedUpdateId = '';
      if (changed.size === 0) { this.notice = '模块已修改，请重新检查更新。'; return; }
      this.pendingWrite = true;
      this.pendingRuntimeApply = runtimeChanged;
      await this.finishSave();
    } catch (_error) {
      this.notice = this.pendingWrite ? '写入未确认，可重试保存。' : '模块更新未完成，请重试。';
    } finally { this.busy = false; }
  }

  private async removeGenerated(module: FeatureModule): Promise<void> {
    if (!module.generated || this.busy || !this.ready) { return; }
    try {
      const answer = await promptAction.showDialog({
        title: '删除模块',
        message: `删除「${module.title}」及其域名规则？`,
        buttons: [{ text: '取消', color: $r('app.color.ui_text_secondary') },
          { text: '删除', color: $r('app.color.ui_text_blue') }]
      });
      if (answer.index === 1 && await this.save(module, null, '', true)) { this.activeId = ''; }
    } catch (_dismissed) {}
  }

  @Builder
  ModuleCard(module: FeatureModule) {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        Stack() {
          Image(module.generated ? $r('app.media.ic_doc') : $r('app.media.ic_shield'))
            .width(18).height(18).fillColor(TunBoxColors.primaryFor(this.themeRevision))
        }.width(36).height(36).borderRadius(11).backgroundColor(TunBoxColors.primaryLightFor(this.themeRevision))
        Column({ space: 3 }) {
          Text(module.title).fontSize(16).fontWeight(FontWeight.Bold).width('100%')
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
          Text(this.sourceLabel(module) + ' · ' + this.moduleStatus(module))
            .fontSize(11).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Toggle({ type: ToggleType.Switch, isOn: this.moduleEnabled(module.id) })
          .selectedColor(TunBoxColors.primaryFor(this.themeRevision))
          .enabled(this.ready && !this.busy && !this.pendingWrite
            && (!module.generated || this.moduleEnabled(module.id) || this.activePresetCount(module) > 0
            || this.customDomains(module.id).length > 0))
          .accessibilityText(module.title + '开关')
          .onChange((enabled: boolean): void => { this.save(module, enabled); })
      }.width('100%')
      if (this.retestLabel(module).length > 0) {
        Text(this.retestLabel(module)).fontSize(12).width('100%')
          .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      }
      if (this.description(module).length > 0) {
        Text(this.description(module)).width('100%').fontSize(13)
          .maxLines(this.activeId === module.id ? 10 : 2).textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      }
      Row({ space: 8 }) {
        Column({ space: 4 }) {
          Text(`规则 ${this.activePresetCount(module)}/${this.presets(module).length} 已选 · 自定义 ${this.customDomains(module.id).length}`)
            .fontSize(12).width('100%').fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
          if (this.versionLabel(module).length > 0) {
            Text(this.versionLabel(module)).fontSize(11).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
          }
        }.layoutWeight(1)
        Button(this.activeId === module.id ? '收起' : '详情', { type: ButtonType.Normal })
          .height(40).fontSize(12).padding({ left: 12, right: 12 }).borderRadius(10).enabled(!this.busy)
          .fontColor(TunBoxColors.primaryFor(this.themeRevision))
          .backgroundColor(TunBoxColors.surfaceSubtle(this.themeRevision))
          .accessibilityText(module.title + (this.activeId === module.id ? '，收起详情' : '，查看详情'))
          .onClick((): void => { this.selectModule(module.id); })
      }.width('100%')
      if (this.activeId === module.id) { this.Details(module) }
    }.width('100%').padding(14).borderRadius(TunBoxGeometry.cardRadius)
      .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
      .border({ width: 1, color: TunBoxColors.cardBorder(this.themeRevision) })
  }

  @Builder
  Details(module: FeatureModule) {
    Column({ space: 9 }) {
      Divider().color(TunBoxColors.cardBorder(this.themeRevision))
      if (this.sourceUrl(module.id).length > 0) {
        Text(this.sourceUrl(module.id)).fontSize(11).width('100%').maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis }).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      }
      if (this.moduleEnabled(module.id)) {
        Button('复测拦截').height(40).width('100%').fontSize(13)
          .enabled(this.ready && !this.busy && !this.pendingWrite)
          .onClick((): void => { this.openModuleRetest(module.id); })
      }
      if (module.generated && this.modules[module.id]?.origin === 'capture') {
        Row({ space: 10 }) {
          Column({ space: 4 }) {
            Text('DNS 快速拒绝').fontSize(14).width('100%').fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
            Text('适合拦截后启动变慢的情况，仅用于精确域名。').fontSize(12).width('100%')
              .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
          }.layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.modules[module.id]?.fastDnsReject === true })
            .selectedColor(TunBoxColors.primaryFor(this.themeRevision))
            .accessibilityText('DNS 快速拒绝')
            .enabled(this.ready && !this.busy && !this.pendingWrite)
            .onChange((checked: boolean): void => { this.save(module, null, '', false, checked); })
        }.width('100%')
      }
      Row({ space: 6 }) {
        Button('编辑规则').height(40).layoutWeight(1).fontSize(12).enabled(this.ready && !this.busy && !this.pendingWrite)
          .onClick((): void => {
            this.getUIContext().getRouter().pushUrl({
              url: 'pages/FeatureModulePresetsPage', params: { moduleId: module.id }
            })
              .catch((): void => { this.notice = '无法打开规则编辑器。'; });
          })
        Button('编辑信息').height(40).layoutWeight(1).fontSize(12).enabled(!this.busy && !this.pendingWrite)
          .onClick((): void => { this.openEditor('edit', module.id); })
        Button('导出模块').height(40).layoutWeight(1).fontSize(12).enabled(!this.busy && !this.pendingWrite)
          .onClick((): void => { this.exportModule(module); })
      }.width('100%')
      if (this.sourceUrl(module.id).length > 0) {
        Button('单独检查更新').height(38).fontSize(12).width('100%').enabled(this.ready && !this.busy && !this.pendingWrite)
          .onClick((): void => { this.checkUpdates(module.id); })
      }
      if (this.customDomains(module.id).length > 0) {
        Text('自定义域名').fontSize(14).fontWeight(FontWeight.Medium).width('100%')
          .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
        if (this.customDomains(module.id).length > DOMAINS_PER_PAGE || this.domainQuery.length > 0) {
          TextInput({ text: this.domainQuery, placeholder: '搜索采集域名' }).height(36)
            .onChange((value: string): void => { this.domainQuery = value; this.domainPage = 0; })
        }
        ForEach(this.pagedDomains(module.id), (domain: string) => {
          Row({ space: 8 }) {
            Column({ space: 3 }) {
              Text(domain).fontSize(12).width('100%').fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
              if (FeatureModules.protectsPlayback(domain)) {
                Text('播放保护 · 不参与拦截').fontSize(11).width('100%')
                  .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
              }
            }.layoutWeight(1)
            Button('移除').height(32).fontSize(12).enabled(this.ready && !this.busy && !this.pendingWrite)
              .accessibilityText('移除 ' + domain)
              .onClick((): void => { this.save(module, null, domain); })
          }.width('100%')
        }, (domain: string): string => domain)
        if (this.matchingDomains(module.id).length === 0) {
          Text('没有匹配的域名').fontSize(12).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        }
        if (this.matchingDomains(module.id).length > DOMAINS_PER_PAGE) {
          Row({ space: 8 }) {
            Button('上一页').height(30).fontSize(11).enabled(this.domainPageIndex(module.id) > 0)
              .onClick((): void => { this.domainPage = this.domainPageIndex(module.id) - 1; })
            Text(`第 ${this.domainPageIndex(module.id) + 1} 页 · ${this.matchingDomains(module.id).length} 条`)
              .fontSize(11).layoutWeight(1)
            Button('下一页').height(30).fontSize(11)
              .enabled((this.domainPageIndex(module.id) + 1) * DOMAINS_PER_PAGE < this.matchingDomains(module.id).length)
              .onClick((): void => { this.domainPage = this.domainPageIndex(module.id) + 1; })
          }.width('100%')
        }
      }
      if (module.generated) {
        Button('删除模块').height(44).width('100%').fontSize(14).fontWeight(FontWeight.Medium)
          .fontColor(TunBoxColors.danger)
          .backgroundColor(TunBoxColors.dangerLight).enabled(this.ready && !this.busy && !this.pendingWrite)
          .onClick((): void => { this.removeGenerated(module); })
      }
    }
    .width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  Metric(kind: string, label: string) {
    Column({ space: 4 }) {
      Text(String(kind === 'modules' ? this.enabledCount : kind === 'rules' ? this.ruleCount : this.sourceCount))
        .fontSize(26).fontWeight(FontWeight.Bold)
        .fontColor(TunBoxTextColors.primaryFor(this.themeRevision)).width('100%')
      Text(label).fontSize(11).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision)).width('100%')
    }.layoutWeight(1).alignItems(HorizontalAlign.Start)
  }

  @Builder
  Overview() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Image($r('app.media.ic_shield')).width(17).height(17).fillColor(TunBoxColors.primaryFor(this.themeRevision))
        Text('规则概览').fontSize(15).fontWeight(FontWeight.Bold).layoutWeight(1)
          .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
        Text(this.runtimeMode === 'direct' || this.runtimeMode === 'global' ? '当前模式不应用模块' : '规则模式')
          .fontSize(11).fontColor(TunBoxColors.primaryFor(this.themeRevision))
      }.width('100%')
      Row({ space: 8 }) {
        this.Metric('modules', '已启用模块')
        this.Metric('rules', '已启用规则')
        this.Metric('sources', 'GitHub 来源')
      }.width('100%')
      Divider().color(TunBoxColors.cardBorder(this.themeRevision))
      Button('自动抓广告 · 30 秒').height(46).width('100%').fontSize(14).fontWeight(FontWeight.Medium)
        .enabled(!this.busy).backgroundColor(TunBoxColors.primaryFor(this.themeRevision))
        .onClick((): void => { this.openAdLogs(); })
      Row({ space: 8 }) {
        Button('新建模块').height(44).layoutWeight(1).fontSize(13).enabled(this.ready && !this.busy && !this.pendingWrite)
          .fontColor(TunBoxColors.primaryFor(this.themeRevision)).backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
          .onClick((): void => { this.openEditor('manual'); })
        Button('导入模块').height(44).layoutWeight(1).fontSize(13).enabled(this.ready && !this.busy && !this.pendingWrite)
          .fontColor(TunBoxColors.primaryFor(this.themeRevision)).backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
          .onClick((): void => { this.openEditor('github'); })
      }.width('100%')
    }.width('100%').padding(14).borderRadius(TunBoxGeometry.cardRadius)
      .backgroundColor(TunBoxColors.surfaceSubtle(this.themeRevision))
      .border({ width: 1, color: TunBoxColors.cardBorder(this.themeRevision) })
  }

  @Builder
  Tool(label: string, icon: Resource, action: () => void, kind: string) {
    Button({ type: ButtonType.Normal }) {
      Column({ space: 5 }) {
        Image(icon).width(18).height(18).fillColor(TunBoxColors.primaryFor(this.themeRevision))
        Text(label).fontSize(12).fontWeight(FontWeight.Medium)
          .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
      }.width('100%')
    }.height(58).layoutWeight(1).borderRadius(12).backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
      .border({ width: 1, color: TunBoxColors.cardBorder(this.themeRevision) })
      .enabled(kind === 'diagnose' ? this.ready :
        this.ready && !this.busy && !this.pendingWrite)
      .accessibilityText(label).onClick((): void => { action(); })
  }

  @Builder
  DomainInspector() {
    Column({ space: 9 }) {
      Text('域名匹配检查').fontSize(15).fontWeight(FontWeight.Bold).width('100%')
        .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
      Row({ space: 8 }) {
        TextInput({ text: this.domainInput, placeholder: 'ads.example.com' }).height(42).layoutWeight(1).maxLength(254)
          .accessibilityText('待检测域名').onChange((value: string): void => { this.domainInput = value; this.diagnosis = null; this.liveDiagnosis = ''; this.diagnosisRevision++; })
          .onSubmit((): void => { this.diagnose(); })
        Button('检测').height(42).enabled(this.domainInput.trim().length > 0)
          .onClick((): void => { this.diagnose(); })
      }.width('100%')
      if (this.diagnosis !== null) {
        Button('探测实际走向').height(36).fontSize(12).enabled(this.runtimeConnected)
          .onClick((): void => { this.diagnose(true); })
        if (this.liveDiagnosis.length > 0) {
          Text('当前 VPN · ' + this.liveDiagnosis).fontSize(13).width('100%')
            .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
        }
        Text('已保存配置 · ' + this.diagnosis.summary).fontSize(13).width('100%').fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
        ForEach(this.diagnosis.matches.slice(this.diagnosisPage * 8, this.diagnosisPage * 8 + 8),
          (match: ModuleDomainMatch) => {
            Row({ space: 6 }) {
              Text(match.title).fontSize(12).layoutWeight(1).fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
              Text(match.detail).fontSize(11).layoutWeight(2).fontColor(match.active ?
                TunBoxColors.primaryFor(this.themeRevision) : TunBoxTextColors.secondaryFor(this.themeRevision))
            }.width('100%')
          }, (match: ModuleDomainMatch, index: number): string => match.id + '/' + match.detail + '/' + index)
        if (this.diagnosis.matches.length > 8) {
          Row({ space: 8 }) {
            Button('上一页').height(34).enabled(this.diagnosisPage > 0)
              .onClick((): void => { this.diagnosisPage--; })
            Text((this.diagnosisPage + 1) + ' / ' + Math.ceil(this.diagnosis.matches.length / 8)).fontSize(12).layoutWeight(1)
            Button('下一页').height(34).enabled((this.diagnosisPage + 1) * 8 < this.diagnosis.matches.length)
              .onClick((): void => { this.diagnosisPage++; })
          }.width('100%')
        }
      } else {
        Text('根据已保存的规则检查覆盖、关闭项和网站分流冲突。').fontSize(12).width('100%')
          .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      }
    }.width('100%').padding(14).borderRadius(TunBoxGeometry.cardRadius)
      .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
  }

  @Builder
  UpdateDesk() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Text(this.checking ? `正在检查 ${this.checked}/${this.checkTotal}` : '更新检查结果')
          .fontSize(15).fontWeight(FontWeight.Bold).layoutWeight(1).fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
        if (this.checking) {
          Button(this.cancelChecks ? '正在结束…' : '结束检查').height(36).fontSize(12)
            .enabled(!this.cancelChecks).onClick((): void => { this.cancelChecks = true; })
        } else {
          Button('收起').height(36).fontSize(12).enabled(!this.busy)
            .onClick((): void => { this.updateRows = []; this.selectedUpdateId = ''; })
        }
      }.width('100%')
      ForEach(this.updateRows, (row: ModuleUpdate) => {
        Column({ space: 8 }) {
          Row({ space: 8 }) {
            Column({ space: 3 }) {
              Text(row.title).fontSize(13).fontWeight(FontWeight.Medium).width('100%')
                .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
              Text(row.message).fontSize(11).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
            }.layoutWeight(1)
            if (row.state === 'review') {
              Button(this.selectedUpdateId === row.id ? '收起差异' : '查看差异').height(36).fontSize(11)
                .onClick((): void => { this.selectUpdate(row.id); })
            }
          }.width('100%')
          if (this.selectedUpdateId === row.id) {
            Text('新增规则默认关闭，已有规则保留开关，本地编辑条目会保留。')
              .fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
            ForEach(row.changes.slice(this.updatePage * 10, this.updatePage * 10 + 10), (change: string) => {
              Text(change).fontSize(12).width('100%').fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
            }, (change: string): string => change)
            if (row.changes.length > 10) {
              Row({ space: 8 }) {
                Button('上一页').height(34).enabled(this.updatePage > 0).onClick((): void => { this.updatePage--; })
                Button('下一页').height(34).enabled((this.updatePage + 1) * 10 < row.changes.length)
                  .onClick((): void => { this.updatePage++; })
              }.width('100%')
            }
            Button('应用此模块变更').height(38).fontSize(12).width('100%').enabled(!this.busy && !this.pendingWrite)
              .onClick((): void => { this.applyUpdates(row.id); })
          }
        }.width('100%').padding(10).borderRadius(9).backgroundColor(TunBoxColors.surfaceSubtle(this.themeRevision))
      }, (row: ModuleUpdate): string => row.id + '/' + row.state)
      if (!this.checking && this.reviewCount() > 1) {
        Button(`批量应用 ${this.reviewCount()} 个模块`).height(42).width('100%').enabled(!this.busy && !this.pendingWrite)
          .onClick((): void => { this.applyUpdates(); })
      }
    }.width('100%').padding(14).borderRadius(TunBoxGeometry.cardRadius)
      .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
  }

  build() {
    Column() {
      TopNavBar({ title: '功能模块', hasBack: true })
      Scroll() {
        Column({ space: 12 }) {
          this.Overview()
          Row({ space: 8 }) {
            this.Tool('在线模块', $r('app.media.ic_globe'), (): void => {
              this.getUIContext().getRouter().pushUrl({ url: 'pages/FeatureModuleCatalogPage' })
                .catch((): void => { this.notice = '无法打开在线模块目录。'; });
            }, 'catalog')
            this.Tool('域名检测', $r('app.media.ic_search'), (): void => { this.diagnosisOpen = !this.diagnosisOpen; }, 'diagnose')
            this.Tool('批量更新', $r('app.media.ic_refresh'), (): void => { this.checkUpdates(); }, 'update')
          }.width('100%')
          if (this.diagnosisOpen) { this.DomainInspector() }
          if (this.checking || this.updateRows.length > 0) { this.UpdateDesk() }
          if (this.notice.length > 0 || this.applyStatus.length > 0) {
            Row({ space: 8 }) {
              Text(this.notice.length > 0 ? this.notice : this.applyStatus === 'applied' ? '最近规则已生效'
                : this.applyStatus === 'saving' ? '正在保存规则…' : this.applyStatus === 'applying' ? '正在应用规则…'
                  : this.applyStatus === 'unsaved' ? '规则保存未确认' : '规则已保存，待应用')
                .fontSize(12).layoutWeight(1).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
              if (this.pendingWrite) {
                Button('重试保存').height(36).fontSize(12).enabled(!this.busy)
                  .onClick((): void => { this.retrySave(); })
              } else if (this.applyStatus === 'pending' || this.applyStatus === 'unsaved' || this.applyStatus === 'saved') {
                Button('重新应用').height(36).fontSize(12).enabled(this.ready && !this.busy)
                  .onClick((): void => { this.reapply(); })
              }
            }.width('100%')
          }
          Row({ space: 8 }) {
            Text('我的模块').fontSize(17).fontWeight(FontWeight.Bold).layoutWeight(1)
              .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
          }.width('100%')
          Select([{ value: '全部模块' }, { value: '已启用' }, { value: '采集生成' }, { value: '在线导入' }])
            .selected(this.moduleFilter).height(36).accessibilityText('按来源筛选模块')
            .onSelect((index: number): void => { this.moduleFilter = index; })
          TextInput({ text: this.moduleSearch, placeholder: '搜索模块、简介或来源' }).height(42)
            .accessibilityText('搜索功能模块').onChange((text: string): void => { this.moduleSearch = text; })
          ForEach(this.visibleModules(), (module: FeatureModule) => {
            this.ModuleCard(module)
          }, (module: FeatureModule): string => module.id + '/' + module.title)
          if (this.visibleModules().length === 0) {
            Text('没有符合条件的模块。').fontSize(13).width('100%')
              .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
          }
        }.width('100%').constraintSize({ maxWidth: 760 }).padding({
          left: TunBoxGeometry.pagePadding, right: TunBoxGeometry.pagePadding, top: 8, bottom: 24
        })
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Auto)
    }.width('100%').height('100%').backgroundColor(TunBoxColors.bgGradientStart(this.themeRevision))
  }
}

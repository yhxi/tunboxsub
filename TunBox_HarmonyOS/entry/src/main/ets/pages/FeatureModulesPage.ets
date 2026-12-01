import { promptAction } from '@kit.ArkUI';
import { TopNavBar } from '../components/TopNavBar';
import { AppSettings, FeatureModulePresetRule, FeatureModuleSetting } from '../commons/models/AppSettings';
import { FeatureModule, FeatureModules } from '../commons/services/FeatureModules';
import { FeatureRuleApply } from '../commons/services/FeatureRuleApply';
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
  @State private updateId: string = '';
  @State private updateChanges: string[] = [];
  @State private updatePage: number = 0;
  private updateRules: FeatureModulePresetRule[] = [];
  private updateBase: string = '';
  private pendingRuntimeApply: boolean = false;

  onPageShow(): void {
    if (!this.busy) { this.load(); }
  }

  private openAdLogs(): void {
    this.getUIContext().getRouter().pushUrl({ url: 'pages/AdLogsPage' })
      .catch((): void => { this.notice = '无法打开广告日志，请重试。'; });
  }

  private openImport(): void {
    this.getUIContext().getRouter().pushUrl({ url: 'pages/FeatureModuleImportPage' })
      .catch((): void => { this.notice = '无法打开模块导入，请重试。'; });
  }

  private async load(): Promise<void> {
    try {
      await SettingsService.init(getContext(this) as Context);
      this.modules = (await SettingsService.load()).featureModules;
      this.ready = true;
    } catch (_error) {
      this.notice = '无法读取模块设置，请重新打开页面。';
    }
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
    deleteModule: boolean = false): Promise<boolean> {
    if (!this.ready || this.busy || this.pendingWrite) { return false; }
    this.busy = true;
    this.notice = '正在保存…';
    let runtimeChanged = false;
    try {
      await SettingsService.patchSettings((current: AppSettings): boolean => {
        const before = current.featureModules[module.id] ?? new FeatureModuleSetting();
        if (deleteModule) {
          runtimeChanged = before.enabled;
          const remaining: Record<string, FeatureModuleSetting> = {};
          for (const id of Object.keys(current.featureModules)) {
            if (id !== module.id) { remaining[id] = current.featureModules[id]; }
          }
          current.featureModules = remaining;
          return true;
        }
        const after = new FeatureModuleSetting();
        after.title = before.title;
        after.sourceUrl = before.sourceUrl;
        after.presetRules = before.presetRules;
        after.enabled = enabled ?? before.enabled;
        after.domains = before.domains.filter((domain: string): boolean => domain !== remove);
        if (module.generated && FeatureModules.effectiveRules(module, after).length === 0) { after.enabled = false; }
        runtimeChanged = before.enabled !== after.enabled ||
          (after.enabled && before.domains.join('\n') !== after.domains.join('\n'));
        current.featureModules[module.id] = after;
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
    if (!result.persisted) { throw new Error(result.message); }
    const settings = await SettingsService.load();
    this.modules = settings.featureModules;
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

  private async checkModuleUpdate(module: FeatureModule): Promise<void> {
    const current = this.modules[module.id];
    if (this.busy || this.pendingWrite || !current?.sourceUrl) { return; }
    this.busy = true;
    this.updateId = '';
    this.notice = '正在读取源规则…';
    try {
      const previous = this.presets(module);
      const source = GitHubAdRuleImport.rawUrl(current.sourceUrl);
      if (source.length === 0) { throw new Error('模块的来源链接无效。'); }
      const draft = GitHubAdRuleImport.parse(await GitHubAdRuleImport.download(source), []);
      if (draft.additions.length === 0) { throw new Error('源文件没有可用的域名规则。'); }
      if (draft.additions.length > FeatureModuleSetting.MAX_PRESET_RULES) { throw new Error('源文件的域名规则数量超限。'); }
      const old = new Map<string, FeatureModulePresetRule>();
      for (const rule of previous) { old.set(rule.domain + '/' + rule.suffix, rule); }
      const changes: string[] = [];
      const next: FeatureModulePresetRule[] = [];
      for (const rule of draft.additions) {
        const key = rule.domain + '/' + rule.suffix;
        const saved = old.get(key);
        if (saved === undefined) { changes.push('新增 · ' + (rule.suffix ? '*.' : '') + rule.domain); }
        next.push(new FeatureModulePresetRule(rule.domain, rule.suffix,
          saved?.enabled === true && !FeatureModules.protectsRule(rule.domain, rule.suffix)));
        old.delete(key);
      }
      old.forEach((rule: FeatureModulePresetRule): void => {
        changes.push('移除 · ' + (rule.suffix ? '*.' : '') + rule.domain);
      });
      if (changes.length === 0) { this.notice = '源规则已是最新。'; return; }
      this.updateRules = next;
      this.updateBase = JSON.stringify(current);
      this.updateChanges = changes;
      this.updatePage = 0;
      this.updateId = module.id;
      this.notice = '';
    } catch (error) {
      this.notice = (error as Error).message || '读取源规则失败，请重试。';
    } finally {
      this.busy = false;
    }
  }

  private async applyModuleUpdate(module: FeatureModule): Promise<void> {
    if (this.busy || this.pendingWrite || this.updateId !== module.id) { return; }
    this.busy = true;
    try {
      let saved = false;
      let runtimeChanged = false;
      await SettingsService.patchSettings((settings: AppSettings): boolean => {
        const current = settings.featureModules[module.id];
        if (JSON.stringify(current) !== this.updateBase) { return false; }
        runtimeChanged = current.enabled;
        current.presetRules = this.updateRules;
        if (FeatureModules.effectiveRules(module, current).length === 0) { current.enabled = false; }
        saved = true;
        return true;
      });
      this.updateId = '';
      if (!saved) { this.notice = '模块已被修改，请重新检查更新。'; return; }
      this.pendingWrite = true;
      this.pendingRuntimeApply = runtimeChanged;
      await this.finishSave();
    } catch (_error) {
      this.notice = this.pendingWrite ? '写入未确认，可重试保存。' : '模块更新失败，请重试。';
    } finally {
      this.busy = false;
    }
  }

  private async removeGenerated(module: FeatureModule): Promise<void> {
    if (!module.generated || this.busy || !this.ready) { return; }
    try {
      const answer = await promptAction.showDialog({
        title: '删除采集模块',
        message: `删除「${module.title}」及其域名规则？`,
        buttons: [{ text: '取消', color: $r('app.color.ui_text_secondary') },
          { text: '删除', color: $r('app.color.ui_text_blue') }]
      });
      if (answer.index === 1 && await this.save(module, null, '', true)) { this.activeId = ''; }
    } catch (_dismissed) {}
  }

  @Builder
  ModuleCard(module: FeatureModule) {
    Row({ space: 10 }) {
      Column({ space: 4 }) {
        Row({ space: 6 }) {
          Text(module.title).fontSize(16).fontWeight(FontWeight.Medium)
            .constraintSize({ maxWidth: '70%' }).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
          Button(this.activeId === module.id ? '收起' : '查看规则', { type: ButtonType.Normal })
            .height(32).fontSize(12).padding({ left: 5, right: 5 }).enabled(!this.busy)
            .fontColor(TunBoxColors.primaryFor(this.themeRevision)).backgroundColor(Color.Transparent)
            .accessibilityText((this.activeId === module.id ? '收起' : '查看') + module.title + '规则')
            .onClick((): void => {
              this.activeId = this.activeId === module.id ? '' : module.id;
              this.domainQuery = '';
              this.domainPage = 0;
            })
        }.width('100%')
        Text(this.sourceUrl(module.id).length > 0
          ? `GitHub 导入 · ${this.activePresetCount(module)}/${this.presets(module).length} 条规则开启`
          : module.generated ? `采集生成 · ${this.customDomains(module.id).length} 条域名规则`
          : `预设 ${this.activePresetCount(module)}/${this.presets(module).length} 条开启 · ${this.customDomains(module.id).length} 条自定义`)
          .fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      }.layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.moduleEnabled(module.id) })
        .selectedColor(TunBoxColors.primaryFor(this.themeRevision))
        .enabled(this.ready && !this.busy && !this.pendingWrite
          && (!module.generated || this.moduleEnabled(module.id) || this.activePresetCount(module) > 0
          || this.customDomains(module.id).length > 0))
        .accessibilityText(module.title)
        .onChange((enabled: boolean): void => { this.save(module, enabled); })
    }
    .width('100%').padding(TunBoxGeometry.cardPadding).borderRadius(TunBoxGeometry.cardRadius)
    .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
    .border({ width: 1, color: TunBoxColors.cardBorder(this.themeRevision) })
  }

  @Builder
  Details(module: FeatureModule) {
    Column({ space: 10 }) {
      Text('智能规则模式下生效。域名规则适用于经过此 VPN 的流量。')
        .fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      if (!module.generated || this.sourceUrl(module.id).length > 0) {
        Divider().color(TunBoxColors.cardBorder(this.themeRevision))
        Button(module.generated ? '编辑导入规则' : '编辑预设规则').height(36).fontSize(13).enabled(this.ready && !this.busy)
          .onClick((): void => {
            this.getUIContext().getRouter().pushUrl({
              url: 'pages/FeatureModulePresetsPage', params: { moduleId: module.id }
            })
              .catch((): void => { this.notice = '无法打开预设规则，请重试。'; });
          })
      }
      if (this.sourceUrl(module.id).length > 0) {
        Button('检查源规则更新').height(40).fontSize(13).enabled(this.ready && !this.busy && !this.pendingWrite)
          .onClick((): void => { this.checkModuleUpdate(module); })
        if (this.updateId === module.id) {
          Text(`共 ${this.updateChanges.length} 项变更。新增规则默认关闭，已有规则沿用启用状态。`)
            .fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
          ForEach(this.updateChanges.slice(this.updatePage * 10, this.updatePage * 10 + 10), (change: string) => {
            Text(change).fontSize(12).width('100%').fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
          }, (change: string): string => change)
          if (this.updateChanges.length > 10) {
            Row({ space: 8 }) {
              Button('上一页').height(36).enabled(this.updatePage > 0)
                .onClick((): void => { this.updatePage--; })
              Button('下一页').height(36).enabled((this.updatePage + 1) * 10 < this.updateChanges.length)
                .onClick((): void => { this.updatePage++; })
            }
          }
          Row({ space: 8 }) {
            Button('取消').height(40).enabled(!this.busy).onClick((): void => { this.updateId = ''; })
            Button('应用变更').height(40).enabled(!this.busy).onClick((): void => { this.applyModuleUpdate(module); })
          }
        }
      }
      if (this.customDomains(module.id).length > 0) {
        Text('采集域名').fontSize(14).fontWeight(FontWeight.Medium).width('100%')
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
        Button('删除模块').fontSize(12).enabled(this.ready && !this.busy)
          .onClick((): void => { this.removeGenerated(module); })
      }
    }
    .width('100%').alignItems(HorizontalAlign.Start).padding(TunBoxGeometry.cardPadding)
    .borderRadius(TunBoxGeometry.cardRadius).backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
  }

  build() {
    Column() {
      TopNavBar({ title: '功能模块', hasBack: true })
      Scroll() {
        Column({ space: 12 }) {
          Row({ space: 8 }) {
            Button('广告日志').height(42).layoutWeight(1).enabled(!this.busy)
              .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
              .fontColor(TunBoxColors.primaryFor(this.themeRevision))
              .onClick((): void => this.openAdLogs())
            Button('导入模块').height(42).layoutWeight(1).enabled(!this.busy)
              .backgroundColor(TunBoxColors.primaryFor(this.themeRevision))
              .onClick((): void => this.openImport())
          }.width('100%')
          if (this.notice.length > 0) {
            Text(this.notice).fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
          }
          if (this.applyStatus === 'saving' || this.applyStatus === 'applying') {
            Text(this.applyStatus === 'saving' ? '正在保存规则…' : '正在应用规则…').fontSize(12).width('100%')
          } else if (this.applyStatus === 'pending' || this.applyStatus === 'unsaved' || this.applyStatus === 'saved'
            || this.applyStatus === 'applied') {
            Text(this.applyStatus === 'applied' ? '最近一次规则更新已生效'
              : this.applyStatus === 'unsaved' ? '规则保存未确认' : '规则已保存，待应用')
              .fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
          }
          if (this.pendingWrite) {
            Button('重试保存').enabled(!this.busy).onClick((): void => { this.retrySave(); })
          } else if ((this.applyStatus === 'pending' || this.applyStatus === 'unsaved' || this.applyStatus === 'saved')
            && this.ready) {
            Button('重新应用').enabled(!this.busy).onClick((): void => { this.reapply(); })
          }
          ForEach(FeatureModules.list(this.modules), (module: FeatureModule) => {
            this.ModuleCard(module)
            if (this.activeId === module.id) { this.Details(module) }
          }, (module: FeatureModule): string => module.id)
        }.width('100%').padding({ left: TunBoxGeometry.pagePadding, right: TunBoxGeometry.pagePadding, bottom: 24 })
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Auto)
    }.width('100%').height('100%').backgroundColor(TunBoxColors.bgGradientStart(this.themeRevision))
  }
}

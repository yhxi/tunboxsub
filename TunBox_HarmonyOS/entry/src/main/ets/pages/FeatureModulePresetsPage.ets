import { promptAction } from '@kit.ArkUI';
import { TopNavBar } from '../components/TopNavBar';
import { RouteLogRows } from '../components/RouteLogRows';
import { AppSettings, FeatureModulePresetRule, FeatureModuleSetting } from '../commons/models/AppSettings';
import { FeatureRuleApply } from '../commons/services/FeatureRuleApply';
import { FeatureModule, FeatureModules } from '../commons/services/FeatureModules';
import { SettingsService } from '../commons/services/SettingsService';
import { TunBoxColors, TunBoxGeometry } from '../theme/TunBoxTokens';
import { TunBoxTextColors } from '../theme/TextColors';

class PresetRow {
  rule: FeatureModulePresetRule;
  index: number;
  constructor(rule: FeatureModulePresetRule, index: number) {
    this.rule = rule;
    this.index = index;
  }
}

@Entry
@Component
struct FeatureModulePresetsPage {
  @StorageLink('theme_revision') themeRevision: number = 0;
  @State private rules: FeatureModulePresetRule[] = [];
  @State private ready: boolean = false;
  @State private busy: boolean = false;
  @State private dirty: boolean = false;
  @State private pendingFlush: boolean = false;
  @State private pendingApply: boolean = false;
  @State private notice: string = '';
  @State private editing: boolean = false;
  @State private editingIndex: number = -1;
  @State private domain: string = '';
  @State private suffix: boolean = false;
  @State private pageTitle: string = '红果预设规则';
  @State private query: string = '';
  @State private matchingCount: number = 0;
  @State private enabledCount: number = 0;
  @State private canSelect: boolean = false;
  @State private selectedAll: boolean = false;
  private readonly visibleRows: RouteLogRows<PresetRow> = new RouteLogRows<PresetRow>();
  private focusedDomain: string = '';
  private focusedSuffix: boolean = false;
  private module: FeatureModule = FeatureModules.HONGGUO;
  private originalOverride: string = 'null';
  private originalDraft: string = '[]';

  aboutToAppear(): void { this.load(); }

  private async load(): Promise<void> {
    try {
      await SettingsService.init(getContext(this) as Context);
      const settings = await SettingsService.load();
      const params = this.getUIContext().getRouter().getParams() as Record<string, Object>;
      const requested = params?.['moduleId'];
      const id = typeof requested === 'string' ? requested : FeatureModules.HONGGUO.id;
      const module = FeatureModules.list(settings.featureModules).find((item: FeatureModule): boolean => item.id === id);
      if (module === undefined) { this.notice = '模块已移除，请返回。'; return; }
      this.module = module;
      this.pageTitle = module.generated ? module.title : '红果预设规则';
      const override = settings.featureModules[module.id]?.presetRules ?? null;
      this.originalOverride = JSON.stringify(override);
      this.rules = FeatureModules.presetRules(module, override).map((rule: FeatureModulePresetRule):
        FeatureModulePresetRule => new FeatureModulePresetRule(rule.domain, rule.suffix,
        rule.enabled && FeatureModules.canEnablePreset(rule)));
      this.originalDraft = JSON.stringify(this.rules);
      const focus = params?.['ruleDomain'];
      if (typeof focus === 'string') {
        this.focusedDomain = FeatureModules.normalizeDomain(focus);
        this.focusedSuffix = params?.['ruleSuffix'] === true;
        this.query = this.focusedDomain;
      }
      this.refreshRows();
      this.ready = true;
    } catch (_error) {
      this.notice = '读取失败，请返回后重试。';
    }
  }

  private updateDraft(rules: FeatureModulePresetRule[]): void {
    this.rules = rules;
    this.dirty = JSON.stringify(rules) !== this.originalDraft;
    this.notice = '';
    this.refreshRows();
  }

  private setRule(index: number, rule: FeatureModulePresetRule): void {
    const next = this.rules.slice();
    next[index] = rule;
    this.updateDraft(next);
  }

  private toggleSelectAll(): void {
    const query = this.query.trim().toLowerCase();
    const enabled = !this.selectedAll;
    this.updateDraft(this.rules.map((rule: FeatureModulePresetRule): FeatureModulePresetRule =>
      rule.domain.toLowerCase().includes(query) && FeatureModules.canEnablePreset(rule)
        ? new FeatureModulePresetRule(rule.domain, rule.suffix, enabled) : rule));
  }

  private beginEdit(index: number): void {
    const rule = this.rules[index];
    this.editingIndex = index;
    this.domain = rule?.domain ?? '';
    this.suffix = rule?.suffix ?? false;
    this.editing = true;
  }

  private applyEdit(): void {
    const host = FeatureModules.normalizeDomain(this.domain);
    if (host.length === 0) { this.notice = '请输入完整域名。'; return; }
    const index = this.editingIndex;
    if (this.rules.some((rule: FeatureModulePresetRule, position: number): boolean =>
      position !== index && rule.domain === host && rule.suffix === this.suffix)) {
      this.notice = '这条规则已经在列表里。';
      return;
    }
    const enabled = (this.rules[index]?.enabled ?? true) && !FeatureModules.protectsRule(host, this.suffix);
    const rule = new FeatureModulePresetRule(host, this.suffix, enabled);
    if (index >= 0) {
      this.setRule(index, rule);
    } else {
      if (this.rules.length >= FeatureModuleSetting.MAX_PRESET_RULES) {
        this.notice = `最多可保存 ${FeatureModuleSetting.MAX_PRESET_RULES} 条预设规则。`;
        return;
      }
      this.updateDraft(this.rules.concat(rule));
    }
    this.editing = false;
  }

  private discardRule(): void {
    const index = this.editingIndex;
    this.updateDraft(this.rules.filter((_rule: FeatureModulePresetRule, position: number): boolean => position !== index));
    this.editing = false;
  }

  private refreshRows(): void {
    const query = this.query.trim().toLowerCase();
    const rows = this.rules.map((rule: FeatureModulePresetRule, index: number): PresetRow => new PresetRow(rule, index))
      .filter((row: PresetRow): boolean => row.rule.domain.toLowerCase().includes(query));
    const selectable = rows.filter((row: PresetRow): boolean => FeatureModules.canEnablePreset(row.rule));
    this.matchingCount = rows.length;
    this.enabledCount = selectable.filter((row: PresetRow): boolean => row.rule.enabled).length;
    this.canSelect = selectable.length > 0;
    this.selectedAll = this.canSelect && this.enabledCount === selectable.length;
    this.visibleRows.replace(rows);
  }

  private async save(): Promise<void> {
    if (!this.ready || this.busy || this.editing || (!this.dirty && !this.pendingFlush && !this.pendingApply)) { return; }
    this.busy = true;
    let conflict = false;
    try {
      if (this.dirty) {
        const draft = this.rules.slice();
        const serialized = JSON.stringify(draft);
        await SettingsService.patchSettings((settings: AppSettings): boolean => {
          const id = this.module.id;
          const saved = settings.featureModules[id];
          if (this.module.generated && saved === undefined) { conflict = true; return false; }
          const current = saved ?? new FeatureModuleSetting();
          if (JSON.stringify(current.presetRules ?? null) !== this.originalOverride) {
            conflict = true;
            return false;
          }
          current.presetRules = draft;
          current.updatedAt = Date.now();
          settings.featureModules[id] = current;
          return true;
        });
        if (conflict) { this.notice = '预设已在别处更新，请重新打开此页。'; return; }
        // 记录已提交到缓存的稿件，刷盘失败时可以直接重试。
        this.originalOverride = serialized;
        this.originalDraft = serialized;
        this.dirty = false;
        this.pendingFlush = true;
      }
      const settings = await SettingsService.load();
      const moduleEnabled = settings.featureModules[this.module.id]?.enabled === true;
      const result = await FeatureRuleApply.save(moduleEnabled, 'feature-module-presets');
      this.pendingFlush = !result.persisted;
      this.pendingApply = result.persisted && result.pending;
      this.notice = result.message;
    } catch (_error) {
      this.notice = '保存或应用未确认，请重试。';
    } finally {
      this.busy = false;
    }
  }

  private async back(): Promise<void> {
    if (this.busy) { return; }
    if (!this.dirty && !this.editing) { this.getUIContext().getRouter().back(); return; }
    try {
      const reply = await promptAction.showDialog({
        title: '预设尚未保存',
        message: '离开会丢弃这次编辑。',
        buttons: [{ text: '继续编辑', color: $r('app.color.ui_text_blue') },
          { text: '放弃', color: $r('app.color.ui_text_secondary') }]
      });
      if (reply.index === 1) { this.getUIContext().getRouter().back(); }
    } catch (_dismissed) {}
  }

  onBackPress(): boolean { this.back(); return true; }

  @Builder
  RuleEditor() {
    Column({ space: 8 }) {
      TextInput({ text: this.domain, placeholder: '域名' }).height(42).width('100%')
        .onChange((value: string): void => { this.domain = value; })
      Select([{ value: '精确域名' }, { value: '域名及子域名' }]).width('100%')
        .selected(this.suffix ? 1 : 0).value(this.suffix ? '域名及子域名' : '精确域名')
        .onSelect((index: number): void => { this.suffix = index === 1; })
      Row({ space: 8 }) {
        Button('取消').height(34).onClick((): void => { this.editing = false; })
        if (this.editingIndex >= 0) {
          Button('移除').height(34).onClick((): void => this.discardRule())
        }
        Button('确认编辑').height(34).layoutWeight(1).enabled(this.domain.trim().length > 0)
          .onClick((): void => this.applyEdit())
      }.width('100%')
    }.width('100%').padding(12).borderRadius(TunBoxGeometry.cardRadius)
      .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
  }

  @Builder
  RuleRow(rule: FeatureModulePresetRule, index: number) {
    Row({ space: 8 }) {
      Column({ space: 4 }) {
        Text(rule.domain).fontSize(13).width('100%').fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
        Text((rule.suffix ? '域名及子域名' : '精确域名')
          + (rule.domain === this.focusedDomain && rule.suffix === this.focusedSuffix ? ' · 日志所指规则' : '')
          + (FeatureModules.protectsRule(rule.domain, rule.suffix) ? ' · 播放保护' : ''))
          .fontSize(11).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      }.layoutWeight(1)
      Button('编辑').height(30).fontSize(12).enabled(!this.busy && !this.editing)
        .accessibilityText('编辑 ' + rule.domain).onClick((): void => this.beginEdit(index))
      Toggle({ type: ToggleType.Switch, isOn: rule.enabled })
        .enabled(!this.busy && !this.editing && FeatureModules.canEnablePreset(rule))
        .selectedColor(TunBoxColors.primaryFor(this.themeRevision))
        .accessibilityText('启用 ' + rule.domain).onChange((enabled: boolean): void => {
          this.setRule(index, new FeatureModulePresetRule(rule.domain, rule.suffix, enabled));
        })
    }.width('100%').padding(10).borderRadius(TunBoxGeometry.cardRadius)
      .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
  }

  build() {
    Column() {
      TopNavBar({ title: this.pageTitle, hasBack: true, onBack: (): void => { this.back(); } })
      Column({ space: 8 }) {
        if (this.ready && !this.editing) {
          Row({ space: 8 }) {
            Text(`${this.matchingCount}/${this.rules.length} 条 · 已启用 ${this.enabledCount}`).layoutWeight(1).fontSize(12)
              .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
            Button((this.selectedAll ? '取消全选' : '全选') + (this.query.trim().length > 0 ? '匹配项' : ''))
              .height(34).fontSize(12).enabled(!this.busy && this.canSelect)
              .onClick((): void => this.toggleSelectAll())
            Button('新增规则').height(34).fontSize(12).enabled(!this.busy)
              .onClick((): void => this.beginEdit(-1))
          }.width('100%')
        }
        if (this.ready && !this.editing) {
          TextInput({ text: this.query, placeholder: '搜索规则域名' }).height(40)
            .onChange((value: string): void => { this.query = value; this.refreshRows(); })
        }
        if (this.editing) { this.RuleEditor() }
        if (this.notice.length > 0) {
          Text(this.notice).fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        }
        if (this.ready && this.matchingCount === 0 && !this.editing) {
          Text('没有匹配的规则。').fontSize(12).width('100%')
            .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        }
        List({ space: 6 }) {
          LazyForEach(this.visibleRows, (row: PresetRow) => {
            ListItem() { this.RuleRow(row.rule, row.index) }
          }, (row: PresetRow): string => `${row.index}|${row.rule.domain}|${row.rule.suffix}|${row.rule.enabled}`)
        }.width('100%').layoutWeight(1).scrollBar(BarState.Auto)
        Button(this.pendingApply && !this.dirty && !this.pendingFlush ? '重新应用' : '保存规则')
          .width('100%').height(44)
          .enabled(this.ready && !this.busy && !this.editing && (this.dirty || this.pendingFlush || this.pendingApply))
          .backgroundColor(TunBoxColors.primaryFor(this.themeRevision))
          .onClick((): void => { this.save(); })
      }.width('100%').layoutWeight(1)
        .padding({ left: TunBoxGeometry.pagePadding, right: TunBoxGeometry.pagePadding, bottom: 16 })
    }.width('100%').height('100%').backgroundColor(TunBoxColors.bgGradientStart(this.themeRevision))
  }
}

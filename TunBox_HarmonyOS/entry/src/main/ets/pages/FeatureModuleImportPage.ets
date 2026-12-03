import { promptAction } from '@kit.ArkUI';
import { util } from '@kit.ArkTS';
import { pasteboard } from '@kit.BasicServicesKit';
import { TopNavBar } from '../components/TopNavBar';
import { RouteLogRows } from '../components/RouteLogRows';
import { AppSettings, FeatureModulePresetRule, FeatureModuleSetting } from '../commons/models/AppSettings';
import { FeatureModule, FeatureModules } from '../commons/services/FeatureModules';
import { FeatureRuleApply } from '../commons/services/FeatureRuleApply';
import { FeatureModuleWorkspace, ModuleDraft, ModuleImportParams } from '../commons/services/FeatureModuleWorkspace';
import { GitHubAdRuleImport } from '../commons/services/GitHubAdRuleImport';
import { RouteLogAdRules } from '../commons/services/RouteLogAdRules';
import { SettingsService } from '../commons/services/SettingsService';
import { TunBoxColors, TunBoxGeometry } from '../theme/TunBoxTokens';
import { TunBoxTextColors } from '../theme/TextColors';

@Entry
@Component
struct FeatureModuleImportPage {
  @StorageLink('theme_revision') themeRevision: number = 0;
  @State private mode: string = 'github';
  @State private link: string = '';
  @State private inputText: string = '';
  @State private name: string = '';
  @State private description: string = '';
  @State private version: string = '';
  @State private rules: FeatureModulePresetRule[] = [];
  @State private domains: string[] = [];
  @State private compatibility: string = '';
  @State private duplicates: number = 0;
  @State private unsupportedRules: number = 0;
  @State private skipped: number = 0;
  @State private protectedCount: number = 0;
  @State private unsupported: string = '';
  @State private author: string = '';
  @State private busy: boolean = false;
  @State private message: string = '';
  @State private query: string = '';
  @State private excluded: string[] = [];
  @State private matchCount: number = 0;
  @State private editable: boolean = false;
  private readonly previewRows: RouteLogRows<FeatureModulePresetRule> = new RouteLogRows<FeatureModulePresetRule>();
  private details: FeatureModuleSetting = new FeatureModuleSetting();
  private moduleId: string = '';
  private openedFromCatalog: boolean = false;
  private originalMeta: string = '';

  aboutToAppear(): void {
    const params = this.getUIContext().getRouter().getParams() as ModuleImportParams | undefined;
    this.mode = params?.mode ?? 'github';
    this.moduleId = params?.moduleId ?? '';
    if (this.mode === 'github' && params?.sourceUrl) {
      this.openedFromCatalog = true;
      this.link = params.sourceUrl;
      this.previewGithub();
    }
    if (this.mode === 'edit') { this.loadMetadata(); }
    if (this.mode === 'capture') {
      this.name = params?.title ?? '';
      this.inputText = params?.text ?? '';
      this.previewText();
    }
  }

  private pageTitle(): string {
    switch (this.mode) {
      case 'edit': return '模块信息';
      case 'manual': return '新建本地模块';
      case 'capture': return '采集规则预览';
      default: return '导入模块';
    }
  }

  private metaKey(state: FeatureModuleSetting): string {
    return JSON.stringify([state.title, state.description, state.version]);
  }

  private async loadMetadata(): Promise<void> {
    this.busy = true;
    try {
      await SettingsService.init(getContext(this) as Context);
      const settings = await SettingsService.load();
      const module = FeatureModules.list(settings.featureModules).find((item: FeatureModule): boolean => item.id === this.moduleId);
      if (module === undefined) { this.message = '该模块已移除。'; return; }
      const value = settings.featureModules[this.moduleId] ?? new FeatureModuleSetting();
      this.name = module.title;
      this.description = value.description;
      this.version = value.version;
      this.originalMeta = this.metaKey(value);
      this.editable = true;
    } catch (_error) { this.message = '无法读取模块信息。'; }
    finally { this.busy = false; }
  }

  private async saveMetadata(): Promise<void> {
    if (!this.editable || !this.name.trim() || this.busy) { return; }
    this.busy = true;
    try {
      let saved = false;
      await SettingsService.patchSettings((settings: AppSettings): boolean => {
        if (!FeatureModules.list(settings.featureModules).some((item: FeatureModule): boolean => item.id === this.moduleId)) {
          return false;
        }
        const state = settings.featureModules[this.moduleId] ?? new FeatureModuleSetting();
        if (this.metaKey(state) !== this.originalMeta) { return false; }
        state.title = this.name.trim();
        state.description = this.description.trim();
        state.version = this.version.trim();
        state.updatedAt = Date.now();
        settings.featureModules[this.moduleId] = state;
        saved = true;
        return true;
      });
      if (!saved) { this.message = '模块信息已变化，请重新打开编辑。'; return; }
      await SettingsService.flushNow();
      promptAction.showToast({ message: '模块信息已保存。' });
      this.getUIContext().getRouter().back();
    } catch (_error) { this.message = '保存未确认，请返回模块列表查看。'; }
    finally { this.busy = false; }
  }

  private clearPreview(): void {
    this.details = new FeatureModuleSetting();
    this.rules = [];
    this.domains = [];
    this.query = '';
    this.excluded = [];
    this.compatibility = '';
    this.duplicates = 0;
    this.unsupportedRules = 0;
    this.skipped = 0;
    this.protectedCount = 0;
    this.unsupported = '';
    this.author = '';
    this.message = '';
    this.refreshPreview();
  }

  private previewKey(rule: FeatureModulePresetRule): string { return FeatureModuleWorkspace.key(rule); }

  private refreshPreview(): void {
    const query = this.query.trim().toLowerCase();
    const matched = this.rules.filter((rule: FeatureModulePresetRule): boolean => rule.domain.toLowerCase().includes(query));
    this.matchCount = matched.length;
    this.previewRows.replace(matched);
  }

  private accept(draft: ModuleDraft): void {
    if (draft.title.length > 0) { this.name = draft.title; }
    this.details = draft.details;
    this.description = draft.details.description;
    this.version = draft.details.version;
    this.rules = draft.rules;
    this.domains = draft.domains;
    this.excluded = [];
    this.compatibility = draft.details.origin === 'github' || draft.unsupported.length > 0
      ? FeatureModuleWorkspace.compatibility(draft) : '';
    this.duplicates = draft.duplicates;
    this.unsupportedRules = draft.unsupportedRules;
    this.skipped = draft.skipped;
    this.unsupported = draft.unsupported;
    this.author = draft.author;
    this.protectedCount = draft.rules.filter((rule: FeatureModulePresetRule): boolean =>
      FeatureModules.protectsRule(rule.domain, rule.suffix)).length;
    this.refreshPreview();
  }

  private selectPreviewRule(rule: FeatureModulePresetRule, selected: boolean): void {
    const key = this.previewKey(rule);
    const excluded = this.excluded.filter((value: string): boolean => value !== key);
    this.excluded = selected ? excluded : excluded.concat([key]);
  }

  private async previewGithub(): Promise<void> {
    if (this.busy) { return; }
    const source = GitHubAdRuleImport.rawUrl(this.link);
    if (source.length === 0) { this.message = '请输入 GitHub 规则文件页或 Raw 链接。'; return; }
    this.busy = true;
    this.clearPreview();
    this.message = '正在读取规则…';
    try {
      const draft = FeatureModuleWorkspace.github(await GitHubAdRuleImport.download(source), true);
      draft.details.sourceUrl = source;
      if (draft.title.length === 0) {
        draft.title = decodeURIComponent(source.substring(source.lastIndexOf('/') + 1))
          .replace(/\.[^.]+$/, '').slice(0, FeatureModuleSetting.MAX_TITLE) || 'GitHub 去广告模块';
      }
      this.accept(draft);
      this.message = '';
    } catch (error) { this.message = (error as Error).message || '读取源规则失败，请重试。'; }
    finally { this.busy = false; }
  }

  private previewText(): void {
    this.clearPreview();
    try {
      const draft = FeatureModuleWorkspace.local(this.inputText, this.mode === 'capture' ? 'capture' : 'manual');
      this.accept(draft);
    } catch (error) { this.message = (error as Error).message || '无法读取规则。'; }
  }

  private async selectFile(): Promise<void> {
    if (this.busy) { return; }
    this.busy = true;
    try {
      const draft = await FeatureModuleWorkspace.selectFile(getContext(this) as Context);
      if (draft !== null) { this.clearPreview(); this.accept(draft); }
    } catch (error) { this.message = (error as Error).message || '无法读取模块文件。'; }
    finally { this.busy = false; }
  }

  private chosenRules(): FeatureModulePresetRule[] {
    return this.rules.filter((rule: FeatureModulePresetRule): boolean => !this.excluded.includes(this.previewKey(rule)));
  }

  private selectedCount(): number { return this.rules.length - this.excluded.length + this.domains.length; }

  private canEnable(): boolean {
    return this.domains.length > 0 || this.chosenRules().some((rule: FeatureModulePresetRule): boolean => rule.enabled);
  }

  private fillDetails(): void {
    this.details.description = this.description.trim();
    this.details.version = this.version.trim();
  }

  private async copyRules(): Promise<void> {
    const chosen = this.chosenRules().concat(this.domains.map((domain: string): FeatureModulePresetRule =>
      new FeatureModulePresetRule(domain, false, true)));
    const text = chosen.filter((rule: FeatureModulePresetRule): boolean => rule.enabled)
      .map((rule: FeatureModulePresetRule): string => FeatureModuleWorkspace.ruleLine(rule)).join('\n');
    if (text.length === 0) { this.message = '没有已选择的启用规则可复制。'; return; }
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text));
      this.message = '已复制选中的启用规则。';
    } catch (_error) { this.message = '无法复制规则。'; }
  }

  private async exportPreview(): Promise<void> {
    if (this.busy || this.selectedCount() === 0) { return; }
    this.busy = true;
    try {
      this.fillDetails();
      const title = this.name.trim() || 'TunboxSub 模块';
      const body = FeatureModuleWorkspace.pack(title, this.details, this.chosenRules(), this.domains);
      if (await FeatureModuleWorkspace.saveFile(getContext(this) as Context, title, body)) { this.message = '模块文件已导出。'; }
    } catch (_error) { this.message = '无法导出模块文件。'; }
    finally { this.busy = false; }
  }

  private async save(enable: boolean = false): Promise<void> {
    const title = this.name.trim();
    if (this.busy || this.selectedCount() === 0 || title.length === 0 || (enable && !this.canEnable())) { return; }
    this.busy = true;
    try {
      await SettingsService.init(getContext(this) as Context);
      this.fillDetails();
      this.details.enabled = enable;
      const id = FeatureModules.GENERATED_PREFIX + util.generateRandomUUID();
      const created = await RouteLogAdRules.create(id,
        title, this.domains, this.chosenRules(), this.details.sourceUrl, this.details);
      if (!created) { this.message = '未能保存，请检查名称、规则或模块数量。'; return; }
      const result = enable ? await FeatureRuleApply.save(true, 'feature-module-create') : null;
      AppStorage.setOrCreate('feature_module_created', (AppStorage.get<number>('feature_module_created') ?? 0) + 1);
      promptAction.showToast({ message: result?.message ?? '模块已保存，默认关闭。' });
      if (this.openedFromCatalog) {
        AppStorage.setOrCreate('captured_feature_module_id', id);
        this.getUIContext().getRouter().back({ url: 'pages/FeatureModulesPage' });
      } else {
        this.getUIContext().getRouter().back();
      }
    } catch (_error) { this.message = '保存未确认，请返回模块列表检查。'; }
    finally { this.busy = false; }
  }

  private back(): void {
    if (!this.busy) { this.getUIContext().getRouter().back(); }
  }

  onBackPress(): boolean { this.back(); return true; }

  @Builder
  RulePreview() {
    Column({ space: 8 }) {
      Text(`选中 ${this.rules.length - this.excluded.length}/${this.rules.length} 条 · 匹配 ${this.matchCount} 条`
        + (this.protectedCount > 0 ? ' · ' + this.protectedCount + ' 条播放保护' : ''))
        .fontSize(14).fontWeight(FontWeight.Medium).width('100%')
        .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
      if (this.skipped > 0 && this.compatibility.length === 0) {
        Text(`跳过 ${this.skipped} 条重复或不支持的条目。`).fontSize(12).width('100%')
          .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      }
      TextInput({ text: this.query, placeholder: '搜索预览规则' }).height(40).enabled(!this.busy)
        .onChange((query: string): void => { this.query = query; this.refreshPreview(); })
      if (this.matchCount === 0) {
        Text('没有匹配的规则。').fontSize(11).width('100%')
          .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      } else {
        List({ space: 6 }) {
          LazyForEach(this.previewRows, (rule: FeatureModulePresetRule) => {
            ListItem() {
              Row({ space: 6 }) {
                Column({ space: 2 }) {
                  Text(rule.domain).fontSize(12).width('100%').fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
                  Text((rule.suffix ? '域名及子域名' : '精确域名')
                    + (FeatureModules.protectsRule(rule.domain, rule.suffix) ? ' · 播放保护' : rule.enabled ? '' : ' · 原为关闭'))
                    .fontSize(11).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
                }.layoutWeight(1)
                Checkbox({ name: this.previewKey(rule) }).select(!this.excluded.includes(this.previewKey(rule)))
                  .enabled(!this.busy).accessibilityText('导入 ' + rule.domain)
                  .onChange((selected: boolean): void => this.selectPreviewRule(rule, selected))
              }.width('100%')
            }
          }, (rule: FeatureModulePresetRule): string => this.previewKey(rule))
        }.width('100%').height(Math.min(300, this.matchCount * 50))
          .nestedScroll({ scrollForward: NestedScrollMode.SELF_FIRST, scrollBackward: NestedScrollMode.SELF_FIRST })
      }
    }.width('100%').padding(12).borderRadius(TunBoxGeometry.cardRadius)
      .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
  }

  @Builder
  Metadata() {
    Column({ space: 8 }) {
      Text('模块名称').fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      TextInput({ text: this.name, placeholder: '例如：常用 App 广告域名' }).fontSize(14).height(44)
        .maxLength(FeatureModuleSetting.MAX_TITLE).enabled(!this.busy)
        .accessibilityText('模块名称').onChange((value: string): void => { this.name = value; })
      Text('简介').fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      TextArea({ text: this.description, placeholder: '可填写适用场景或维护说明' }).fontSize(13).height(70)
        .maxLength(FeatureModuleSetting.MAX_DESCRIPTION).enabled(!this.busy)
        .accessibilityText('模块简介').onChange((value: string): void => { this.description = value; })
      TextInput({ text: this.version, placeholder: '版本号（可选）' }).fontSize(13).height(42)
        .maxLength(FeatureModuleSetting.MAX_VERSION).enabled(!this.busy)
        .accessibilityText('模块版本号').onChange((value: string): void => { this.version = value; })
    }.width('100%').padding(14).borderRadius(TunBoxGeometry.cardRadius)
      .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
  }

  build() {
    Column() {
      TopNavBar({ title: this.pageTitle(), hasBack: true, onBack: (): void => this.back() })
      Scroll() {
        Column({ space: 12 }) {
          if (this.mode === 'github' || this.mode === 'file') {
            Row({ space: 8 }) {
              Button('GitHub 链接').height(42).layoutWeight(1).enabled(!this.busy)
                .backgroundColor(this.mode === 'github' ? TunBoxColors.primaryFor(this.themeRevision) :
                  TunBoxColors.surfaceSubtle(this.themeRevision))
                .fontColor(this.mode === 'github' ? TunBoxColors.textOnPrimaryFor(this.themeRevision) :
                  TunBoxTextColors.primaryFor(this.themeRevision))
                .onClick((): void => { if (this.mode !== 'github') { this.mode = 'github'; this.clearPreview(); } })
              Button('本地文件').height(42).layoutWeight(1).enabled(!this.busy)
                .backgroundColor(this.mode === 'file' ? TunBoxColors.primaryFor(this.themeRevision) :
                  TunBoxColors.surfaceSubtle(this.themeRevision))
                .fontColor(this.mode === 'file' ? TunBoxColors.textOnPrimaryFor(this.themeRevision) :
                  TunBoxTextColors.primaryFor(this.themeRevision))
                .onClick((): void => { if (this.mode !== 'file') { this.mode = 'file'; this.clearPreview(); } })
            }.width('100%')
            if (this.mode === 'github') {
              TextInput({ text: this.link, placeholder: 'GitHub 规则文件链接' }).fontSize(14).height(46)
                .maxLength(2048).enabled(!this.busy).onChange((value: string): void => {
                  this.link = value;
                  this.clearPreview();
                })
              Button('读取并预览').width('100%').height(44).enabled(!this.busy && this.link.trim().length > 0)
                .onClick((): void => { this.previewGithub(); })
            } else {
              Text('支持 TunboxSub 模块包及文本规则文件。其他格式会提取其中的域名拦截规则。')
                .fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
              Button('选择文件并预览').width('100%').height(44).enabled(!this.busy)
                .onClick((): void => { this.selectFile(); })
            }
          }
          if (this.mode === 'manual') {
            Text('每行填一个精确域名、*.域名或 DOMAIN 拦截规则。').width('100%').fontSize(12)
              .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
            TextArea({ text: this.inputText, placeholder: 'ads.example.com\n*.tracking.example.net' })
              .height(140).fontSize(14).maxLength(262144).enabled(!this.busy)
              .accessibilityText('域名规则文本')
              .onChange((value: string): void => { this.inputText = value; this.clearPreview(); })
            Button('预览域名规则').width('100%').height(44).enabled(!this.busy && this.inputText.trim().length > 0)
              .onClick((): void => { this.previewText(); })
          }
          if (this.mode === 'capture') {
            Text('每条规则会拦截所列域名。包含子域名的条目会标出范围，可取消勾选。')
              .width('100%').fontSize(13).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
          }
          if (this.compatibility.length > 0) {
            Column({ space: 6 }) {
              Text(this.compatibility).fontSize(15).fontWeight(FontWeight.Medium).width('100%')
                .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
              if (this.author.length > 0) {
                Text(this.name + ' · ' + this.author).fontSize(12).width('100%')
                  .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
              }
              if (this.unsupported.length > 0) {
                Text('不会启用 · ' + this.unsupported).fontSize(12).width('100%')
                  .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
              }
              if (this.duplicates > 0 || this.unsupportedRules > 0 || this.protectedCount > 0) {
                Text(`重复 ${this.duplicates} 条 · 不兼容 ${this.unsupportedRules} 条 · 受保护 ${this.protectedCount} 条`)
                  .fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
              }
            }.width('100%').padding(14).borderRadius(TunBoxGeometry.cardRadius)
              .backgroundColor(TunBoxColors.surfaceSubtle(this.themeRevision))
          }
          if (this.rules.length > 0) { this.RulePreview() }
          if (this.domains.length > 0) {
            Text(`另含 ${this.domains.length} 条自定义域名，随模块一起保存。`)
              .fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
            Text(this.domains.join(' · ')).fontSize(12).width('100%').fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
          }
          if (this.rules.length + this.domains.length > 0 || (this.mode === 'edit' && this.editable)) {
            this.Metadata()
          }
          if (this.mode === 'edit' && this.editable) {
            Button('保存模块信息').width('100%').height(44).enabled(!this.busy && this.name.trim().length > 0)
              .onClick((): void => { this.saveMetadata(); })
          } else if (this.rules.length + this.domains.length > 0) {
            Row({ space: 8 }) {
              Button('复制规则').height(42).layoutWeight(1).enabled(!this.busy && this.canEnable())
                .onClick((): void => { this.copyRules(); })
              Button('导出文件').height(42).layoutWeight(1).enabled(!this.busy && this.selectedCount() > 0)
                .onClick((): void => { this.exportPreview(); })
            }.width('100%')
            Row({ space: 8 }) {
              Button('保存模块').height(44).layoutWeight(1)
                .enabled(!this.busy && this.name.trim().length > 0 && this.selectedCount() > 0)
                .onClick((): void => { this.save(); })
              Button('保存并启用').height(44).layoutWeight(1)
                .backgroundColor(TunBoxColors.primaryFor(this.themeRevision))
                .enabled(!this.busy && this.name.trim().length > 0 && this.canEnable())
                .onClick((): void => { this.save(true); })
            }.width('100%')
          }
          if (this.message.length > 0) {
            Text(this.message).fontSize(13).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
          }
        }.width('100%').constraintSize({ maxWidth: 720 }).padding({
          left: TunBoxGeometry.pagePadding, right: TunBoxGeometry.pagePadding, top: 8, bottom: 24
        })
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Auto)
    }.width('100%').height('100%').backgroundColor(TunBoxColors.bgGradientStart(this.themeRevision))
  }
}

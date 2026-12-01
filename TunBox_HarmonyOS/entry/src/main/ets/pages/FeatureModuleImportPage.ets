import { promptAction } from '@kit.ArkUI';
import { util } from '@kit.ArkTS';
import { TopNavBar } from '../components/TopNavBar';
import { RouteLogRows } from '../components/RouteLogRows';
import { FeatureModulePresetRule, FeatureModuleSetting } from '../commons/models/AppSettings';
import { FeatureModules } from '../commons/services/FeatureModules';
import { GitHubAdRuleImport } from '../commons/services/GitHubAdRuleImport';
import { RouteLogAdRules } from '../commons/services/RouteLogAdRules';
import { SettingsService } from '../commons/services/SettingsService';
import { TunBoxColors, TunBoxGeometry } from '../theme/TunBoxTokens';
import { TunBoxTextColors } from '../theme/TextColors';

@Entry
@Component
struct FeatureModuleImportPage {
  @StorageLink('theme_revision') themeRevision: number = 0;
  @State private link: string = '';
  @State private name: string = '';
  @State private rules: FeatureModulePresetRule[] = [];
  @State private skipped: number = 0;
  @State private protectedCount: number = 0;
  @State private busy: boolean = false;
  @State private message: string = '';
  @State private query: string = '';
  @State private excluded: string[] = [];
  @State private matchCount: number = 0;
  private readonly previewRows: RouteLogRows<FeatureModulePresetRule> = new RouteLogRows<FeatureModulePresetRule>();
  private sourceUrl: string = '';

  private setLink(value: string): void {
    this.link = value;
    this.name = '';
    this.sourceUrl = '';
    this.rules = [];
    this.query = '';
    this.excluded = [];
    this.refreshPreview();
    this.skipped = 0;
    this.protectedCount = 0;
    this.message = '';
  }

  private previewKey(rule: FeatureModulePresetRule): string { return rule.domain + '|' + rule.suffix; }

  private refreshPreview(): void {
    const query = this.query.trim().toLowerCase();
    const matched = this.rules.filter((rule: FeatureModulePresetRule): boolean => rule.domain.toLowerCase().includes(query));
    this.matchCount = matched.length;
    this.previewRows.replace(matched);
  }

  private selectPreviewRule(rule: FeatureModulePresetRule, selected: boolean): void {
    const key = this.previewKey(rule);
    const excluded = this.excluded.filter((value: string): boolean => value !== key);
    this.excluded = selected ? excluded : excluded.concat([key]);
  }

  private async preview(): Promise<void> {
    if (this.busy) { return; }
    const source = GitHubAdRuleImport.rawUrl(this.link);
    if (source.length === 0) {
      this.message = '请输入 GitHub 规则文件页或 Raw 链接。';
      return;
    }
    this.busy = true;
    this.message = '正在读取规则…';
    this.rules = [];
    this.query = '';
    this.excluded = [];
    this.refreshPreview();
    this.sourceUrl = '';
    try {
      const result = GitHubAdRuleImport.parse(await GitHubAdRuleImport.download(source), []);
      if (result.additions.length === 0) {
        this.message = '文件里没有可导入的域名拦截规则。';
        return;
      }
      if (result.additions.length > FeatureModuleSetting.MAX_PRESET_RULES) {
        this.message = `此文件有 ${result.additions.length} 条域名规则，单个模块最多支持 ${FeatureModuleSetting.MAX_PRESET_RULES} 条。`;
        return;
      }
      this.sourceUrl = source;
      if (this.name.trim().length === 0) {
        const file = source.substring(source.lastIndexOf('/') + 1);
        this.name = decodeURIComponent(file).replace(/\.[^.]+$/, '').slice(0, FeatureModuleSetting.MAX_TITLE)
          || '导入的去广告模块';
      }
      this.rules = result.additions;
      this.refreshPreview();
      this.skipped = result.skipped + result.duplicates;
      this.protectedCount = result.protectedCount;
      this.message = '';
    } catch (_error) {
      this.message = '读取失败，请确认文件可公开访问且手机能连接 GitHub。';
    } finally {
      this.busy = false;
    }
  }

  private async save(): Promise<void> {
    const title = this.name.trim();
    if (this.busy || this.rules.length <= this.excluded.length || this.sourceUrl.length === 0 || title.length === 0) { return; }
    this.busy = true;
    try {
      await SettingsService.init(getContext(this) as Context);
      const draft = this.rules.filter((rule: FeatureModulePresetRule): boolean => !this.excluded.includes(this.previewKey(rule)))
        .map((rule: FeatureModulePresetRule): FeatureModulePresetRule =>
        new FeatureModulePresetRule(rule.domain, rule.suffix, !FeatureModules.protectsRule(rule.domain, rule.suffix)));
      const created = await RouteLogAdRules.create(FeatureModules.GENERATED_PREFIX + util.generateRandomUUID(),
        title, [], draft, this.sourceUrl);
      if (!created) {
        this.message = '未能保存，请检查名称或模块数量。';
        return;
      }
      promptAction.showToast({ message: '模块已保存，默认关闭。' });
      this.getUIContext().getRouter().back();
    } catch (_error) {
      this.message = '保存未确认，请返回模块列表检查。';
    } finally {
      this.busy = false;
    }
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
      if (this.skipped > 0) {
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
                    + (FeatureModules.protectsRule(rule.domain, rule.suffix) ? ' · 播放保护' : ''))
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

  build() {
    Column() {
      TopNavBar({ title: '导入模块', hasBack: true, onBack: (): void => this.back() })
      Scroll() {
        Column({ space: 10 }) {
          Text('粘贴 GitHub 规则文件链接。支持精确域名和域名后缀的拒绝规则。')
            .fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
          TextInput({ text: this.link, placeholder: 'GitHub 文件链接' }).fontSize(14).height(44)
            .maxLength(2048).enabled(!this.busy).onChange((value: string): void => this.setLink(value))
          Button('读取并预览').width('100%').height(40).enabled(!this.busy && this.link.trim().length > 0)
            .onClick((): void => { this.preview(); })
          if (this.message.length > 0) {
            Text(this.message).fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
          }
          if (this.rules.length > 0) {
            this.RulePreview()
            TextInput({ text: this.name, placeholder: '模块名称' }).fontSize(14).height(44)
              .maxLength(FeatureModuleSetting.MAX_TITLE).enabled(!this.busy)
              .onChange((value: string): void => { this.name = value; })
            Button('保存模块').width('100%').height(44)
              .enabled(!this.busy && this.name.trim().length > 0 && this.rules.length > this.excluded.length)
              .backgroundColor(TunBoxColors.primaryFor(this.themeRevision)).onClick((): void => { this.save(); })
          }
        }.width('100%').padding({ left: TunBoxGeometry.pagePadding, right: TunBoxGeometry.pagePadding, bottom: 24 })
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Auto)
    }.width('100%').height('100%').backgroundColor(TunBoxColors.bgGradientStart(this.themeRevision))
  }
}

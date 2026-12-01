import { TopNavBar } from '../components/TopNavBar';
import { SubscriptionDomainRuleStore } from '../commons/services/SubscriptionDomainRuleStore';
import { SubscriptionService } from '../commons/services/SubscriptionService';
import { TunBoxColors, TunBoxGeometry } from '../theme/TunBoxTokens';
import { TunBoxTextColors } from '../theme/TextColors';

const PAGE_LINES = 40;
const MAX_DISPLAY_LINE = 1024;

@Entry
@Component
struct SubscriptionPreviewPage {
  @StorageLink('theme_revision') themeRevision: number = 0;
  @State private profileName: string = '';
  @State private fullYaml: boolean = false;
  @State private loading: boolean = true;
  @State private keyword: string = '';
  @State private errorText: string = '';
  @State private visibleText: string = '';
  @State private total: number = 0;
  @State private pageNumber: number = 1;
  @State private pageCount: number = 1;
  private profileId: string = '';
  private rulePreview: string[] | null = null;
  private yamlLines: string[] | null = null;
  private readonly scroller: Scroller = new Scroller();
  private filtered: string[] = [];

  aboutToAppear(): void {
    const params = this.getUIContext().getRouter().getParams() as Record<string, Object>;
    const id = params?.['profileId'];
    if (typeof id !== 'string' || id.length === 0) {
      this.loading = false;
      this.errorText = '找不到订阅配置';
      return;
    }
    this.profileId = id;
    this.profileName = SubscriptionService.instance().subscriptions.find((sub) => sub.id === id)?.name ?? '';
    this.load();
  }

  private async load(): Promise<void> {
    this.loading = true;
    this.errorText = '';
    try {
      if (this.fullYaml && this.yamlLines === null) {
        const yaml = await SubscriptionDomainRuleStore.exportYaml(this.profileId);
        this.yamlLines = yaml.split(/\r?\n/);
      } else if (!this.fullYaml && this.rulePreview === null) {
        this.rulePreview = await SubscriptionDomainRuleStore.previewRules(this.profileId);
      }
      this.filter();
    } catch (error) {
      this.errorText = (error as Error).message || '无法读取订阅配置';
    } finally {
      this.loading = false;
    }
  }

  private switchView(fullYaml: boolean): void {
    if (this.loading || this.fullYaml === fullYaml) { return; }
    this.fullYaml = fullYaml;
    this.load();
  }

  private filter(): void {
    const key = this.keyword.trim().toLowerCase();
    const match = (line: string): boolean => key.length === 0 || line.toLowerCase().includes(key);
    if (this.fullYaml) {
      const lines = (this.yamlLines ?? []).filter(match);
      this.total = lines.length;
      this.filtered = [];
      for (const line of lines) {
        if (line.length <= MAX_DISPLAY_LINE) {
          this.filtered.push(line);
          continue;
        }
        for (let offset = 0; offset < line.length; offset += MAX_DISPLAY_LINE) {
          this.filtered.push(line.slice(offset, offset + MAX_DISPLAY_LINE));
        }
      }
    } else {
      this.filtered = (this.rulePreview ?? []).filter(match);
      this.total = this.filtered.length;
    }
    this.pageCount = Math.max(1, Math.ceil(this.filtered.length / PAGE_LINES));
    this.showPage(1);
  }

  private showPage(number: number): void {
    this.pageNumber = number;
    const start = (number - 1) * PAGE_LINES;
    this.visibleText = this.filtered.slice(start, start + PAGE_LINES).join(this.fullYaml ? '\n' : '\n\n');
    if (!this.loading && this.total > 0) { this.scroller.scrollEdge(Edge.Top); }
  }

  @Builder
  ViewButton(label: string, yaml: boolean) {
    Button(label)
      .layoutWeight(1).height(36).enabled(!this.loading)
      .fontColor(this.fullYaml === yaml ? TunBoxColors.textOnPrimaryFor(this.themeRevision)
        : TunBoxTextColors.primaryFor(this.themeRevision))
      .backgroundColor(this.fullYaml === yaml ? TunBoxColors.primaryFor(this.themeRevision)
        : TunBoxColors.surfaceCard(this.themeRevision))
      .onClick((): void => this.switchView(yaml))
  }

  build() {
    Column({ space: 0 }) {
      TopNavBar({ title: '预览配置', hasBack: true })
      Column({ space: 10 }) {
        if (this.profileName.length > 0) {
          Text(this.profileName).fontSize(14).fontWeight(FontWeight.Medium).width('100%')
            .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
        }
        Row({ space: 8 }) {
          this.ViewButton('规则', false)
          this.ViewButton('完整 YAML', true)
        }.width('100%')
        TextInput({ text: this.keyword, placeholder: this.fullYaml ? '搜索配置内容' : '搜索域名、规则或节点' })
          .width('100%').height(40).enabled(!this.loading && this.errorText.length === 0)
          .onChange((value: string): void => { this.keyword = value; this.filter(); })
        if (this.loading || this.errorText.length > 0 || this.total === 0) {
          Text(this.loading ? '正在读取配置…' : this.errorText.length > 0 ? this.errorText
            : this.keyword.trim().length > 0 ? '没有匹配的内容' : '暂无规则')
            .fontSize(13).width('100%').padding({ top: 12 })
            .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        } else {
          Row() {
            Text(this.fullYaml ? `${this.total} 行` : `${this.total} 条规则`)
              .fontSize(12).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
            Blank()
            if (this.pageCount > 1) {
              Text(`${this.pageNumber} / ${this.pageCount} 页`)
                .fontSize(12).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
            }
          }.width('100%')
          Scroll(this.scroller) {
            Text(this.visibleText).width('100%').padding(12).fontSize(13)
              .fontFamily('monospace').wordBreak(WordBreak.BREAK_ALL)
              .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
          }
          .width('100%').layoutWeight(1).scrollBar(BarState.Auto)
          .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision)).borderRadius(TunBoxGeometry.cardRadius)
          if (this.pageCount > 1) {
            Row({ space: 8 }) {
              Button('上一页').layoutWeight(1).enabled(this.pageNumber > 1)
                .onClick((): void => this.showPage(this.pageNumber - 1))
              Button('下一页').layoutWeight(1).enabled(this.pageNumber < this.pageCount)
                .onClick((): void => this.showPage(this.pageNumber + 1))
            }.width('100%')
          }
        }
      }
      .width('100%').layoutWeight(1)
      .padding({ left: TunBoxGeometry.pagePadding, right: TunBoxGeometry.pagePadding, bottom: 16 })
    }
    .width('100%').height('100%').backgroundColor(TunBoxColors.bgGradientStart(this.themeRevision))
  }
}

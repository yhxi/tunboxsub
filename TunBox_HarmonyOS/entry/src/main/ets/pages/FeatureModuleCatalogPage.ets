import { TopNavBar } from '../components/TopNavBar';
import { RouteLogRows } from '../components/RouteLogRows';
import { ModuleImportParams } from '../commons/services/FeatureModuleWorkspace';
import { LoonPluginEntry, LoonPluginIndex } from '../commons/services/LoonPluginIndex';
import { TunBoxColors, TunBoxGeometry } from '../theme/TunBoxTokens';
import { TunBoxTextColors } from '../theme/TextColors';

const PAGE_SIZE = 40;

@Entry
@Component
struct FeatureModuleCatalogPage {
  @StorageLink('theme_revision') themeRevision: number = 0;
  @State private query: string = '';
  @State private grouped: boolean = true;
  @State private loading: boolean = true;
  @State private error: string = '';
  @State private total: number = 0;
  @State private shown: number = 0;
  private entries: LoonPluginEntry[] = [];
  private results: LoonPluginEntry[] = [];
  private readonly rows: RouteLogRows<LoonPluginEntry> = new RouteLogRows<LoonPluginEntry>();
  private readonly scroll: Scroller = new Scroller();

  aboutToAppear(): void { this.load(false); }

  private async load(force: boolean): Promise<void> {
    this.error = '';
    this.loading = true;
    try {
      this.entries = await LoonPluginIndex.load(force);
      this.filter();
    } catch (_error) {
      this.error = this.entries.length > 0 ? '目录刷新失败，仍可浏览已加载的条目。' : '在线目录加载失败。';
    } finally {
      this.loading = false;
    }
  }

  private filter(): void {
    this.results = LoonPluginIndex.search(this.entries, this.query, this.grouped);
    this.total = this.results.length;
    this.shown = Math.min(PAGE_SIZE, this.total);
    this.rows.replace(this.results.slice(0, this.shown));
    this.scroll.scrollToIndex(0);
  }

  private more(): void {
    this.shown = Math.min(this.shown + PAGE_SIZE, this.total);
    this.rows.replace(this.results.slice(0, this.shown));
  }

  private preview(entry: LoonPluginEntry): void {
    const params = new ModuleImportParams();
    params.sourceUrl = entry.url;
    this.getUIContext().getRouter().pushUrl({ url: 'pages/FeatureModuleImportPage', params })
      .catch((): void => { this.error = '无法打开插件预览。'; });
  }

  @Builder
  EntryCard(entry: LoonPluginEntry) {
    Row({ space: 12 }) {
      Column({ space: 5 }) {
        Text(entry.title).fontSize(15).fontWeight(FontWeight.Medium).width('100%').maxLines(2)
          .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
        Text(entry.author + ' · ' + entry.channel + (entry.updated ? ' · ' + entry.updated.slice(0, 10) : ''))
          .fontSize(12).width('100%').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        if (entry.summary.length > 0) {
          Text(entry.summary).fontSize(12).width('100%').maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        }
      }.layoutWeight(1)
      Button('预览').height(36).fontSize(12)
        .accessibilityText('预览 ' + entry.title)
        .onClick((): void => { this.preview(entry); })
    }.width('100%').padding(12).borderRadius(TunBoxGeometry.cardRadius)
      .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
  }

  build() {
    Column() {
      TopNavBar({ title: '在线模块', hasBack: true })
      Column({ space: 10 }) {
        TextInput({ text: this.query, placeholder: '搜索 App、插件或作者' })
          .height(44).maxLength(80).accessibilityText('搜索在线模块')
          .onChange((value: string): void => { this.query = value; this.filter(); })
        Row({ space: 8 }) {
          Text(this.loading ? '正在读取目录…' : `${this.total} 个结果`)
            .fontSize(12).layoutWeight(1).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
          Button(this.grouped ? '按应用聚合' : '显示全部版本', { type: ButtonType.Normal })
            .height(34).fontSize(12)
            .onClick((): void => { this.grouped = !this.grouped; this.filter(); })
          Button(this.error.length > 0 ? '重试' : '刷新', { type: ButtonType.Normal })
            .height(34).fontSize(12).enabled(!this.loading)
            .onClick((): void => { this.load(true); })
        }.width('100%')
        if (this.error.length > 0) {
          Text(this.error).fontSize(13).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        }
        if (this.total > 0) {
          List({ space: 8, scroller: this.scroll }) {
            LazyForEach(this.rows, (entry: LoonPluginEntry) => {
              ListItem() { this.EntryCard(entry) }
            }, (entry: LoonPluginEntry): string => entry.url + '|' + entry.updated)
          }.width('100%').layoutWeight(1).scrollBar(BarState.Auto)
            .onReachEnd((): void => { if (this.shown < this.total) { this.more(); } })
        } else if (!this.loading && this.error.length === 0) {
          Text('没有匹配的插件。').fontSize(13).width('100%')
            .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        }
      }.width('100%').layoutWeight(1).constraintSize({ maxWidth: 760 }).padding({
        left: TunBoxGeometry.pagePadding, right: TunBoxGeometry.pagePadding, top: 8, bottom: 16
      })
    }.width('100%').height('100%').backgroundColor(TunBoxColors.bgGradientStart(this.themeRevision))
  }
}

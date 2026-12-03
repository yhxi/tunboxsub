import { GitHubAdRuleImport } from '../commons/services/GitHubAdRuleImport';
import { TopNavBar } from '../components/TopNavBar';
import { RouteLogRows } from '../components/RouteLogRows';
import { FeatureModuleWorkspace, ModuleImportParams } from '../commons/services/FeatureModuleWorkspace';
import { LoonPluginEntry, LoonPluginIndex } from '../commons/services/LoonPluginIndex';
import { TunBoxColors, TunBoxGeometry } from '../theme/TunBoxTokens';
import { TunBoxTextColors } from '../theme/TextColors';

const PAGE_SIZE = 40;

@Entry
@Component
struct FeatureModuleCatalogPage {
  @StorageLink('theme_revision') themeRevision: number = 0;
  @State private query: string = '';
  @State private selectedApp: string = '';
  @State private byAuthor: boolean = false;
  @State private checkingUrl: string = '';
  @State private compatibility: Record<string, string> = {};
  private versionCounts: Map<string, number> = new Map<string, number>();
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
      if (force) { this.compatibility = {}; }
      this.filter();
    } catch (_error) {
      this.error = this.entries.length > 0 ? '目录刷新失败，仍可浏览已加载的条目。' : '在线目录加载失败。';
    } finally {
      this.loading = false;
    }
  }

  private filter(): void {
    if (this.selectedApp.length > 0) {
      this.results = this.entries.filter((entry: LoonPluginEntry): boolean => entry.app === this.selectedApp);
      if (this.byAuthor) {
        this.results.sort((a: LoonPluginEntry, b: LoonPluginEntry): number =>
          a.author.localeCompare(b.author) || b.updated.localeCompare(a.updated));
      }
    } else {
      this.versionCounts.clear();
      for (const entry of this.entries) {
        this.versionCounts.set(entry.app, (this.versionCounts.get(entry.app) ?? 0) + 1);
      }
      this.results = LoonPluginIndex.search(this.entries, this.query, true);
    }
    this.total = this.results.length;
    this.shown = Math.min(PAGE_SIZE, this.total);
    this.rows.replace(this.results.slice(0, this.shown));
    this.scroll.scrollToIndex(0);
  }

  private more(): void {
    this.shown = Math.min(this.shown + PAGE_SIZE, this.total);
    this.rows.replace(this.results.slice(0, this.shown));
  }

  private async checkCompatibility(entry: LoonPluginEntry): Promise<void> {
    if (this.checkingUrl.length > 0 || this.loading) { return; }
    this.checkingUrl = entry.url;
    let label: string;
    try {
      const body = await GitHubAdRuleImport.download(entry.url);
      const parsed = GitHubAdRuleImport.parse(body, []);
      label = parsed.additions.length === 0 && parsed.plugin.describe().length === 0
        ? '没有可用的域名规则' : FeatureModuleWorkspace.compatibility(FeatureModuleWorkspace.github(body, true));
    } catch (error) {
      label = (error as Error).message || '检查失败，可重试';
    }
    const next: Record<string, string> = {};
    for (const key of Object.keys(this.compatibility)) { next[key] = this.compatibility[key]; }
    next[entry.url] = label;
    this.compatibility = next;
    this.checkingUrl = '';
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
        Text(this.selectedApp.length === 0 ? entry.app : entry.title).fontSize(15).fontWeight(FontWeight.Medium).width('100%').maxLines(2)
          .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
        Text(entry.author + ' · ' + entry.channel + (entry.updated ? ' · ' + entry.updated.slice(0, 10) : ''))
          .fontSize(12).width('100%').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        if (this.selectedApp.length > 0 && (this.compatibility[entry.url] ?? '').length > 0) {
          Text(this.compatibility[entry.url]).fontSize(12).width('100%')
            .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
        }
        if (entry.summary.length > 0) {
          Text(entry.summary).fontSize(12).width('100%').maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        }
      }.layoutWeight(1)
      Column({ space: 6 }) {
        if (this.selectedApp.length === 0 && (this.versionCounts.get(entry.app) ?? 0) > 1) {
          Button((this.versionCounts.get(entry.app) ?? 0) + ' 个版本').height(36).fontSize(12)
            .onClick((): void => { this.selectedApp = entry.app; this.byAuthor = false; this.filter(); })
        } else {
          Button('预览').height(36).fontSize(12)
            .accessibilityText('预览 ' + entry.title)
            .onClick((): void => { this.preview(entry); })
          if (this.selectedApp.length > 0) {
            Button(this.checkingUrl === entry.url ? '检查中…' : '检查兼容性').height(34).fontSize(11)
              .enabled(this.checkingUrl.length === 0 && !this.loading)
              .onClick((): void => { this.checkCompatibility(entry); })
          }
        }
      }
    }.width('100%').padding(12).borderRadius(TunBoxGeometry.cardRadius)
      .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
  }

  build() {
    Column() {
      TopNavBar({ title: '在线模块', hasBack: true })
      Column({ space: 10 }) {
        if (this.selectedApp.length === 0) {
          TextInput({ text: this.query, placeholder: '搜索 App、插件或作者' })
            .height(44).maxLength(80).accessibilityText('搜索在线模块')
            .onChange((value: string): void => { this.query = value; this.filter(); })
        } else {
          Row({ space: 8 }) {
            Button('返回目录').height(34).fontSize(12)
              .onClick((): void => { this.selectedApp = ''; this.filter(); })
            Text(this.selectedApp).layoutWeight(1).fontSize(15).fontWeight(FontWeight.Medium)
              .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
          }.width('100%')
        }
        Row({ space: 8 }) {
          Text(this.loading ? '正在读取目录…' : this.total + (this.selectedApp.length > 0 ? ' 个版本' : ' 个应用'))
            .fontSize(12).layoutWeight(1).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
          if (this.selectedApp.length > 0) {
            Button(this.byAuthor ? '作者排序' : '最近更新').height(34).fontSize(12)
              .onClick((): void => { this.byAuthor = !this.byAuthor; this.filter(); })
          }
          Button(this.error.length > 0 ? '重试' : '刷新', { type: ButtonType.Normal })
            .height(34).fontSize(12).enabled(!this.loading && this.checkingUrl.length === 0)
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

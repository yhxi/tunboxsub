/**
 * 实时连接面板（对齐 Clash Verge / NekoBox 的连接查看器）
 *
 * 数据源：内核 GET /connections（ClashApiService.listConnections），2s 轮询；
 * 未连接/内核不可达时给出明确提示，不假装列表为空。
 * 操作：单条点击关闭（带确认）、一键关闭全部；展示流量/规则链/出口节点/持续时间。
 */
import { router, promptAction , LengthMetrics} from '@kit.ArkUI';
import { UnifiedScheduler } from '../commons/services/UnifiedScheduler';
import { TunBoxColors, TunBoxMotion, TunBoxGeometry} from '../theme/TunBoxTokens';
import { Ui } from '../theme/UiTokens';
import { TopNavBar } from '../components/TopNavBar';
import { RouteLogRows } from '../components/RouteLogRows';
import { AppLogger } from '../commons/utils/AppLogger';
import { ConnectionOrchestrator } from '../commons/services/ConnectionOrchestrator';
import { SubscriptionService } from '../commons/services/SubscriptionService';
import { ConnectionEntry } from '../commons/services/ClashApiService';

const TAG = 'ConnectionsPage';
/** 轮询周期与主页流量采样一致（TRAFFIC_POLL_INTERVAL_MS 语义） */
const POLL_INTERVAL_MS = 2000;

@Entry
@Component
struct ConnectionsPage {
  @StorageLink('theme_revision') themeRevision: number = 0;
  @State entries: ConnectionEntry[] = [];
  @State reachable: boolean = true;
  @State refreshing: boolean = false;
  @State private query: string = '';
  @State private closingAll: boolean = false;
  @State private matchCount: number = 0;
  private readonly visibleRows: RouteLogRows<ConnectionEntry> = new RouteLogRows<ConnectionEntry>();
  /** 已知节点名（用于把 chains 还原成真实出口节点名；空数组 = 不做交集过滤） */
  private knownNames: string[] = [];
  private orchestrator: ConnectionOrchestrator = ConnectionOrchestrator.instance();
  private subs: SubscriptionService = SubscriptionService.instance();
  private pollTimer: number = -1;
  private bootstrapTimer: number = -1;
  private pageVisible: boolean = false;
  private pageGeneration: number = 0;

  onPageShow(): void {
    this.stopPoll();
    this.pageVisible = true;
    const generation = this.pageGeneration;
    // 入场转场期间不抢 UI 线程：首帧建表延到转场之后（2026-10-17 用户反馈进入页面卡顿）
    this.bootstrapTimer = setTimeout((): void => {
      this.bootstrapTimer = -1;
      this.bootstrap(generation).catch((e: Object): void => {
        AppLogger.warn(TAG, `bootstrap failed: ${AppLogger.errText(e)}`);
      });
    }, 240);
  }

  onPageHide(): void {
    this.stopPoll();
  }

  aboutToDisappear(): void {
    this.stopPoll();
  }

  private async bootstrap(generation: number): Promise<void> {
    if (!this.isCurrentPage(generation)) { return; }
    const ctx = getContext(this) as Context;
    this.orchestrator.init(ctx);
    await this.subs.init(ctx);
    if (!this.isCurrentPage(generation)) { return; }
    this.knownNames = this.subs.nodes.map((n) => n.name);
    await this.refreshOnce(generation);
    if (this.isCurrentPage(generation)) { this.startPoll(); }
  }

  @State private paused: boolean = false;
  @State private newestFirst: boolean = false;
  private refreshRevision: number = 0;

  private togglePause(): void {
    this.paused = !this.paused;
    this.refreshRevision++;
    this.refreshing = false;
    if (!this.paused) { this.refreshOnce(); }
  }

  private startPoll(): void {
    if (this.pollTimer >= 0) {
      return;
    }
    this.pollTimer = UnifiedScheduler.every((): void => {
      this.refreshOnce();
    }, POLL_INTERVAL_MS);
  }

  private stopPoll(): void {
    this.pageVisible = false;
    this.pageGeneration++;
    this.refreshing = false;
    if (this.bootstrapTimer >= 0) {
      clearTimeout(this.bootstrapTimer);
      this.bootstrapTimer = -1;
    }
    if (this.pollTimer >= 0) {
      UnifiedScheduler.clear(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  private isCurrentPage(generation: number): boolean {
    return this.pageVisible && generation === this.pageGeneration;
  }

  private async refreshOnce(generation: number = this.pageGeneration): Promise<void> {
    if (!this.isCurrentPage(generation) || this.refreshing || this.paused) {
      return;
    }
    const revision = ++this.refreshRevision;
    this.refreshing = true;
    try {
      const list = await this.orchestrator.api.listConnections(this.knownNames);
      if (!this.isCurrentPage(generation) || revision !== this.refreshRevision) { return; }
      if (list === null) {
        this.reachable = false;
      } else {
        this.reachable = true;
        this.entries = list;
        this.refreshVisibleRows();
      }
    } catch (e) {
      if (this.isCurrentPage(generation) && revision === this.refreshRevision) { this.reachable = false; }
      AppLogger.warn(TAG, `refresh failed: ${AppLogger.errText(e)}`);
    } finally {
      if (this.isCurrentPage(generation) && revision === this.refreshRevision) { this.refreshing = false; }
    }
  }

  private async closeEntry(entry: ConnectionEntry): Promise<void> {
    if (this.paused) { return; }
    const ok = await this.orchestrator.api.closeConnection(entry.id);
    promptAction.showToast({
      message: ok ? '已关闭该连接' : '关闭失败，请重试'
    });
    await this.refreshOnce();
  }

  private async closeAll(): Promise<void> {
    if (this.paused || !this.reachable || this.closingAll || this.entries.length === 0) { return; }
    const generation = this.pageGeneration;
    this.closingAll = true;
    try {
      const result = await promptAction.showDialog({
        title: '关闭全部连接',
        message: '正在播放、下载或访问的内容可能会中断。',
        buttons: [{ text: '取消', color: $r('app.color.ui_text_secondary') },
          { text: '关闭全部', color: $r('app.color.ui_text_blue') }]
      });
      if (result.index !== 1 || !this.isCurrentPage(generation) || !this.reachable) { return; }
      const ok = await this.orchestrator.api.closeAllConnections();
      promptAction.showToast({ message: ok ? '已关闭全部连接' : '操作失败，请重试' });
      await this.refreshOnce(generation);
    } catch (_error) {
      // The system can dismiss the confirmation without producing a button result.
    } finally { this.closingAll = false; }
  }

  private refreshVisibleRows(): void {
    const query = this.query.trim().toLowerCase();
    const visible = query.length === 0 ? this.entries : this.entries.filter((entry: ConnectionEntry): boolean =>
      `${this.titleOf(entry)} ${entry.rule} ${this.chainOf(entry)}`.toLowerCase().includes(query));
    const sorted = visible.slice().sort((a: ConnectionEntry, b: ConnectionEntry): number =>
      this.newestFirst ? b.startMs - a.startMs : (b.download + b.upload) - (a.download + a.upload));
    this.visibleRows.replace(sorted);
    this.matchCount = visible.length;
  }

  private formatBytes(total: number): string {
    if (total < 1024) {
      return `${Math.round(total)} B`;
    }
    const kb = total / 1024;
    if (kb < 1024) {
      return `${kb.toFixed(1)} KB`;
    }
    const mb = kb / 1024;
    if (mb < 1024) {
      return `${mb.toFixed(1)} MB`;
    }
    return `${(mb / 1024).toFixed(2)} GB`;
  }

  private formatAge(startMs: number): string {
    if (startMs <= 0) {
      return '';
    }
    const sec = Math.max(0, Math.floor((Date.now() - startMs) / 1000));
    if (sec < 60) {
      return `${sec}s`;
    }
    const mm = Math.floor(sec / 60);
    if (mm < 60) {
      return `${mm}m${sec % 60}s`;
    }
    return `${Math.floor(mm / 60)}h${mm % 60}m`;
  }

  /** 连接行主标题：host（或 IP）:port，超长省略 */
  private titleOf(entry: ConnectionEntry): string {
    const host = entry.host.length > 0 ? entry.host : '(未知目标)';
    return entry.port > 0 ? `${host}:${entry.port}` : host;
  }

  /** 出口链摘要：chain 最多取末两级，避免超长 */
  private chainOf(entry: ConnectionEntry): string {
    if (entry.outbound.length > 0) {
      return entry.outbound;
    }
    if (entry.chains.length === 0) {
      return '';
    }
    return entry.chains.slice(-2).join(' → ');
  }

  build() {
    Stack() {
      Column().width('100%').height('100%')
        // 与其余页面同一条背景渐变：原来这页是平色，从设置页推进来时底部颜色会跳一下
        .linearGradient({ angle: 180, colors: [[TunBoxColors.bgGradientStart(this.themeRevision), 0.0], [TunBoxColors.bgGradientEnd(this.themeRevision), 1.0]] })
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      Column() {
        // ── 顶栏（文档 §2.1 TopNavBar，右侧保留既有「关闭全部 / 刷新」入口）──
        TopNavBar({ title: '实时连接', hasBack: true }) {
          Row({ space: 10 }) {
            Text('关闭全部')
              .fontSize(13)
              .fontWeight(FontWeight.Bold)
              .fontColor(!this.paused && this.reachable && !this.closingAll && this.entries.length > 0
                ? Ui.error : Ui.textTertiaryFor(this.themeRevision))
              .onClick(() => {
                if (this.entries.length > 0) {
                  this.closeAll();
                }
              })
            Text(this.paused ? '继续刷新' : '暂停刷新')
              .fontSize(13).fontWeight(FontWeight.Medium).fontColor(Ui.primaryFor(this.themeRevision))
              .onClick(() => this.togglePause())
          }
        }

        if (this.reachable && this.entries.length > 0) {
          TextInput({ text: this.query, placeholder: '筛选域名、规则或出口' }).height(38)
            .margin({ left: 18, right: 18 })
            .onChange((query: string): void => { this.query = query; this.refreshVisibleRows(); })
        }
        Row({ space: 12 }) {
          Button(this.newestFirst ? '排序 · 最新建立' : '排序 · 流量最大')
            .fontSize(12).height(34)
            .onClick((): void => { this.newestFirst = !this.newestFirst; this.refreshVisibleRows(); })
          if (this.paused) {
            Text('已暂停 · 显示快照').fontSize(12).fontColor(Ui.textSecondaryFor(this.themeRevision))
          }
        }.width('100%').padding({ left: 18, right: 18, top: 6, bottom: 6 })
        Text(this.reachable ? `活动连接 ${this.matchCount}/${this.entries.length} 条` : '上次列表已过期')
          .fontSize(12).fontColor(Ui.textTertiaryFor(this.themeRevision)).width('100%').padding({ left: 18, right: 18 })

        if (!this.reachable) {
          Column({ space: 8 }) {
            Text('内核连接接口不可达').fontSize(15).fontWeight(FontWeight.Bold).fontColor(Ui.textPrimaryFor(this.themeRevision))
            Text('未连接 VPN 或内核 controller 未就绪。连接成功后回到本页即可查看实时连接。')
              .fontSize(12).fontColor(Ui.textSecondaryFor(this.themeRevision))
          }
          .width('100%').padding(18).margin({ left: 18, right: 18, top: 14 })
          .borderRadius(22).backgroundColor(Ui.surface(this.themeRevision))
          .borderWidth(1).borderColor(Ui.glassEdge(this.themeRevision))
          .alignItems(HorizontalAlign.Start)
          Blank().layoutWeight(1)
        } else if (this.matchCount === 0) {
          Column({ space: 6 }) {
            Text(this.entries.length === 0 ? '当前没有活动连接' : '没有匹配的连接')
              .fontSize(14).fontColor(Ui.textSecondaryFor(this.themeRevision))
            Text(this.entries.length === 0 ? '产生流量后会显示连接目标、规则和出口节点' : '可更换关键词查看其他连接')
              .fontSize(11).fontColor(Ui.textTertiaryFor(this.themeRevision))
          }
          .width('100%').padding(24).margin({ left: 18, right: 18, top: 14 })
          .borderRadius(22).backgroundColor(Ui.surface(this.themeRevision))
          .borderWidth(1).borderColor(Ui.glassEdge(this.themeRevision))
          Blank().layoutWeight(1)
        } else {
          List({ space: 8 }) {
            LazyForEach(this.visibleRows, (entry: ConnectionEntry) => {
              ListItem() {
                Column({ space: 4 }) {
                  Row({ space: 8 }) {
                    Text(entry.network.toUpperCase())
                      .fontSize(10).fontWeight(FontWeight.Bold)
                      .fontColor(entry.network === 'udp' ? Ui.warning : Ui.textBlueFor(this.themeRevision))
                      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                      .borderRadius(6)
                      .backgroundColor(Ui.surfaceMuted(this.themeRevision))
                    Text(this.titleOf(entry))
                      .fontSize(13).fontWeight(FontWeight.Bold).fontColor(Ui.textPrimaryFor(this.themeRevision))
                      .layoutWeight(1).maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(this.formatBytes(entry.upload + entry.download))
                      .fontSize(11).fontColor(Ui.textSecondaryFor(this.themeRevision)).fontFamily('monospace')
                  }.width('100%')
                  if (this.chainOf(entry).length > 0) {
                    Text(this.chainOf(entry))
                      .fontSize(11).fontColor(Ui.textSecondaryFor(this.themeRevision)).width('100%').maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  Row({ space: 8 }) {
                    Text(entry.rule.length > 0 ? entry.rule : '无规则')
                      .fontSize(10).fontColor(Ui.textTertiaryFor(this.themeRevision)).layoutWeight(1).maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(`↑${this.formatBytes(entry.upload)} ↓${this.formatBytes(entry.download)}`)
                      .fontSize(10).fontColor(Ui.textTertiaryFor(this.themeRevision)).fontFamily('monospace')
                    if (this.formatAge(entry.startMs).length > 0) {
                      Text(this.formatAge(entry.startMs))
                        .fontSize(10).fontColor(Ui.textTertiaryFor(this.themeRevision)).fontFamily('monospace')
                    }
                    Text('断开').enabled(!this.paused)
                      .fontSize(11).fontWeight(FontWeight.Bold).fontColor(Ui.error)
                      .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                      .borderRadius(10).backgroundColor(Ui.statusTint)
                      .onClick(() => this.closeEntry(entry))
                  }.width('100%')
                }
                .width('100%')
                .padding(14)
                .borderRadius(16)
                .backgroundColor(Ui.surface(this.themeRevision))
                .borderWidth(1)
                .borderColor(Ui.glassEdge(this.themeRevision))
              }
            }, (entry: ConnectionEntry): string =>
              `${entry.id}|${entry.upload}|${entry.download}|${entry.rule}|${this.chainOf(entry)}|${this.formatAge(entry.startMs)}`)
          }.edgeEffect(EdgeEffect.Spring)
        .fadingEdge(true, { fadingEdgeLength: LengthMetrics.vp(TunBoxGeometry.scrollFadeEdge) })
          .width('100%').layoutWeight(1)
          .padding({ left: 18, right: 18, top: 10, bottom: 20 })
          .scrollBar(BarState.Auto)
        }
      }.width('100%').height('100%')
    }.width('100%').height('100%')
  }

  /** 路由推入式子页统一转场：水平滑动 + 淡入淡出（与页签切换同规格，见 TunBoxMotion） */
  pageTransition() {
    PageTransitionEnter({ duration: TunBoxMotion.ms, curve: TunBoxMotion.curve })
      .translate({ x: TunBoxMotion.slidePercent, y: 0 }).opacity(0)
    PageTransitionExit({ duration: TunBoxMotion.ms, curve: TunBoxMotion.curve })
      .translate({ x: `-${TunBoxMotion.slidePercent}`, y: 0 }).opacity(0)
  }
}

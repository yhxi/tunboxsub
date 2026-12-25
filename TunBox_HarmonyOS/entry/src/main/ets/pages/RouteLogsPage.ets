import { promptAction } from '@kit.ArkUI';
import { util } from '@kit.ArkTS';
import { pasteboard } from '@kit.BasicServicesKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { TopNavBar } from '../components/TopNavBar';
import { RouteLogRows } from '../components/RouteLogRows';
import { RouteLogCapture } from '../commons/services/RouteLogCapture';
import { matchRouteLogApp, matchesRouteLogBundle, routeLogDomainHint, routeLogHintForBundle, routeLogSearchMatches,
  RouteLogAppMatch, RouteLogRecord } from '../commons/services/RouteLogRecord';
import { ActiveRuleInspector } from '../commons/services/ActiveRuleInspector';
import { AppRoutingPolicy } from '../commons/services/AppRoutingPolicy';
import { SiteRoutingPolicy } from '../commons/services/SiteRoutingPolicy';
import { ProfileRepository } from '../commons/tunbox/ProfileRepository';
import { TunBoxColors, TunBoxGeometry } from '../theme/TunBoxTokens';
import { TunBoxTextColors } from '../theme/TextColors';

const APP_SAMPLE_SECONDS = 15;

@Entry
@Component
struct RouteLogsPage {
  @StorageLink('theme_revision') themeRevision: number = 0;
  @StorageLink('route_log_minutes') private remainingMinutes: number = 0;
  @State private phase: string = 'idle';
  @State private logFailure: string = '';
  @State private recording: boolean = false;
  @State private keyword: string = '';
  @State private selectedApp: string = '';
  @State private targetBundle: string = '';
  @State private targetLabel: string = '';
  @State private targetBypassedAtOpen: boolean = false;
  @State private relatedOnly: boolean = false;
  @State private appSample: boolean = false;
  @State private sampleHasStarted: boolean = false;
  @State private sampleSeconds: number = 0;
  @State private interruptions: number = 0;
  @State private apps: string[] = [];
  @State private count: number = 0;
  @State private hasRecords: boolean = false;
  @State private allCaptures: boolean = false;
  @State private omitted: number = 0;
  @State private newestFirst: boolean = true;
  @State private routeFilter: string = '';
  private exporting: boolean = false;
  private rowActionsOpen: boolean = false;
  private capture: RouteLogCapture = RouteLogCapture.instance();
  private sampleLaunched: boolean = false;
  private countdownTimer: number = -1;
  private readonly results: RouteLogRows<RouteLogRecord> = new RouteLogRows<RouteLogRecord>();
  private flushTimer: number = -1;
  private readonly listener: () => void = (): void => this.scheduleRefresh();

  aboutToAppear(): void {
    const params = this.getUIContext().getRouter().getParams() as Record<string, string> | undefined;
    this.targetBundle = params?.appBundle ?? '';
    this.targetLabel = params?.appLabel || this.targetBundle;
    this.targetBypassedAtOpen = params?.appVpnRoute === 'bypass';
    this.appSample = params?.startAppSample === 'yes' && AppRoutingPolicy.isBundleName(this.targetBundle);
    if (this.appSample) {
      this.capture = new RouteLogCapture('');
      return;
    }
    this.relatedOnly = this.targetBundle.length > 0 && !this.targetBypassedAtOpen
      && (routeLogHintForBundle(this.targetBundle) !== undefined || this.capture.snapshot(true).some(
        (row: RouteLogRecord): boolean => matchRouteLogApp(row, this.targetBundle) === RouteLogAppMatch.PACKAGE));
  }

  onPageShow(): void {
    this.capture.addListener(this.listener);
    if (this.appSample && !this.sampleLaunched) { this.startAppSample(); }
    else { this.capture.refresh(); }
    this.refresh();
  }

  onPageHide(): void { this.detach(); }

  aboutToDisappear(): void {
    this.detach();
    if (this.appSample && this.capture.enabled()) { this.capture.stop(); }
  }

  private detach(): void {
    this.capture.removeListener(this.listener);
    if (this.flushTimer >= 0) { clearTimeout(this.flushTimer); this.flushTimer = -1; }
    this.stopSampleCountdown();
  }

  private startAppSample(): void {
    if (this.capture.enabled()) { return; }
    this.sampleLaunched = true;
    this.capture.clear();
    this.keyword = '';
    this.routeFilter = '';
    this.capture.start(getContext(this) as Context, APP_SAMPLE_SECONDS, true);
    this.refresh();
  }

  private stopSampleCountdown(): void {
    if (this.countdownTimer >= 0) { clearInterval(this.countdownTimer); this.countdownTimer = -1; }
  }

  private updateSampleStatus(): void {
    this.sampleHasStarted = this.capture.hasOpenedStream();
    this.sampleSeconds = this.sampleHasStarted ? this.capture.remainingSeconds() : 0;
    if (!this.recording || !this.sampleHasStarted) { this.stopSampleCountdown(); return; }
    if (this.countdownTimer < 0) {
      this.countdownTimer = setInterval((): void => { this.sampleSeconds = this.capture.remainingSeconds(); }, 250);
    }
  }

  private scheduleRefresh(): void {
    if (this.flushTimer >= 0) { return; }
    this.flushTimer = setTimeout((): void => {
      this.flushTimer = -1;
      this.refresh();
    }, 180);
  }

  private refresh(): void {
    const rows = this.capture.snapshot(this.allCaptures);
    const apps = Array.from(new Set(rows.map((row: RouteLogRecord): string => row.app)
      .concat([this.selectedApp]).filter((app: string): boolean => app.length > 0))).sort();
    if (this.apps.join('\n') !== apps.join('\n')) { this.apps = apps; }
    const filtered = this.filteredRows(rows);
    this.results.replace(filtered);
    this.count = filtered.filter((row: RouteLogRecord): boolean => !row.interrupted).length;
    this.interruptions = rows.filter((row: RouteLogRecord): boolean => row.interrupted).length;
    this.hasRecords = this.capture.hasRows();
    this.omitted = this.capture.omittedCount(this.allCaptures);
    this.recording = this.capture.enabled();
    this.phase = this.capture.phase();
    this.logFailure = this.capture.failureReason();
    if (this.appSample) { this.updateSampleStatus(); }
  }

  private filteredRows(rows: RouteLogRecord[]): RouteLogRecord[] {
    const key = this.keyword.trim().toLowerCase();
    const related = this.targetBundle.length > 0 && this.relatedOnly;
    const unfiltered = !related && this.selectedApp.length === 0 && this.routeFilter.length === 0 && key.length === 0;
    const filtered = rows.filter((row: RouteLogRecord): boolean => {
      if (row.interrupted) { return unfiltered; }
      if (related && matchRouteLogApp(row, this.targetBundle) === RouteLogAppMatch.NONE) { return false; }
      if (this.routeFilter.length > 0 && this.routeFilter !== this.routeKind(row)) { return false; }
      if (this.appSample) {
        const matchesTarget = matchesRouteLogBundle(row.app, this.targetBundle);
        const hasIdentity = this.hasBundleIdentity(row.app);
        if (!matchesTarget && hasIdentity) { return false; }
        return row.destination.toLowerCase().includes(key) || row.app.toLowerCase().includes(key)
          || (matchesTarget && this.targetLabel.toLowerCase().includes(key))
          || (!hasIdentity && '来源未确认'.includes(key));
      }
      return (this.selectedApp.length === 0 || this.selectedApp === row.app)
        && routeLogSearchMatches(row, key, this.targetBundle, this.targetLabel);
    });
    return this.newestFirst ? filtered : filtered.reverse();
  }

  private async exportLogs(raw: boolean = false): Promise<void> {
    if (this.exporting) { return; }
    const rows = this.filteredRows(this.capture.snapshot(this.allCaptures));
    const count = rows.filter((row: RouteLogRecord): boolean => !row.interrupted).length;
    if (count === 0) {
      promptAction.showToast({ message: '当前筛选没有可导出的记录' });
      return;
    }
    let index = 0;
    const targets = new Map<string, number>();
    const lines = rows.map((row: RouteLogRecord): string => {
      const unconfirmed = this.appSample && !this.hasBundleIdentity(row.app);
      if (!raw) {
        if (row.interrupted) { return '采集中断，期间记录可能缺失'; }
        if (!targets.has(row.destination)) { targets.set(row.destination, ++index); }
        const transport = row.network.toLowerCase() === 'udp' ? 'UDP' : 'TCP';
        return `目标 ${targets.get(row.destination)} · ${transport} · ${this.routeLabel(row)}` + (unconfirmed ? ' · 来源未确认' : '');
      }
      return row.interrupted
      ? `${new Date(row.receivedAt).toISOString()} · 采集中断，期间记录可能缺失`
      : `${new Date(row.receivedAt).toISOString()} · ${row.network} · ${row.destination} · ${this.routeLabel(row)} · ${row.route}`
        + (row.rule.length > 0 ? ` · 规则 ${row.rule}` : '')
        + (unconfirmed ? ' · 来源未确认' : '')
        + (!unconfirmed && row.app.length > 0 ? ` · 来源 ${row.app}` : '');
    });
    this.exporting = true;
    try {
      if (raw) {
        const result = await promptAction.showDialog({
          title: '导出原始日志',
          message: '文件包含实际访问地址、应用、出口和记录时间。请检查接收方后再分享。',
          buttons: [{ text: '取消', color: $r('app.color.ui_text_secondary') },
            { text: '导出原始日志', color: $r('app.color.ui_text_blue') }]
        });
        if (result.index !== 1) { return; }
      }
      const dialog = new picker.DocumentViewPicker(getContext(this) as Context);
      const options = new picker.DocumentSaveOptions();
      options.newFileNames = [raw ? `TunboxSub-route-logs-${Date.now()}.txt` : 'TunboxSub-route-logs-redacted.txt'];
      options.fileSuffixChoices = ['实时日志|.txt'];
      const uris = await dialog.save(options);
      if (uris.length === 0) { return; }
      const file = await fs.open(uris[0], fs.OpenMode.WRITE_ONLY | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        const bytes = new util.TextEncoder().encodeInto(lines.join('\n') + '\n');
        if (await fs.write(file.fd, bytes.buffer) !== bytes.byteLength) { throw new Error('Incomplete log export'); }
      } finally {
        await fs.close(file);
      }
      promptAction.showToast({ message: `已导出 ${count} 条连接日志` });
    } catch (_error) {
      promptAction.showToast({ message: '日志导出失败，请重试' });
    } finally {
      this.exporting = false;
    }
  }

  private toggle(): void {
    if (this.capture.enabled()) {
      this.capture.stop();
    } else {
      if (this.appSample) { this.startAppSample(); return; }
      this.allCaptures = false;
      this.capture.start(getContext(this) as Context);
    }
    this.refresh();
  }

  private statusText(): string {
    if (this.appSample) {
      if (!this.recording) {
        if (this.sampleHasStarted) { return this.capture.timedOut() ? '15 秒采集已结束' : '采集已停止'; }
        return this.capture.timedOut() ? '日志流未就绪，未开始采集。可再试一次。' : '采集未开始或已取消';
      }
      if (this.phase === 'open') { return '正在采集 · 切到目标应用操作'; }
      if (this.phase === 'waiting') { return '等待 VPN 连接，日志流就绪后开始计时'; }
      if (this.phase === 'paused' || this.phase === 'retrying') { return '日志流暂时断开，正在等待恢复'; }
      return '正在连接日志流…';
    }
    if (this.phase === 'open') { return '正在记录 · 切到其他应用后仍会记录'; }
    if (!this.recording && this.capture.timedOut()) { return '已自动停止 · 本次记录已保留'; }
    if (this.phase === 'connecting') { return '正在连接日志流…'; }
    if (this.phase === 'waiting') { return '等待 VPN 连接'; }
    if (this.phase === 'paused') { return 'VPN 已断开，日志已暂停'; }
    if (this.phase === 'retrying') {
      if (this.logFailure === 'controller') { return '日志接口暂不可用，正在重试…'; }
      if (this.logFailure === 'handshake') { return '日志连接未建立，正在重试…'; }
      return '采集中断，正在重连…';
    }
    return '日志已关闭';
  }

  private routeKind(row: RouteLogRecord): string {
    if (row.failed) { return 'failed'; }
    if (row.route === 'DIRECT' || row.route.endsWith('[DIRECT]')) { return 'direct'; }
    if (row.route === 'REJECT' || row.route.endsWith('[REJECT]')
      || row.route === 'REJECT-DROP' || row.route.endsWith('[REJECT-DROP]')) { return 'blocked'; }
    return 'proxy';
  }

  private routeLabel(row: RouteLogRecord): string {
    switch (this.routeKind(row)) {
      case 'failed': return '连接失败';
      case 'direct': return '直连';
      case 'blocked': return '已拦截';
      default: return row.route === 'GLOBAL' ? '全局代理' : '代理';
    }
  }

  private timeLabel(ms: number): string {
    const date = new Date(ms);
    return `${String(date.getHours()).padStart(2, '0')}:${String(date.getMinutes()).padStart(2, '0')}:${String(date.getSeconds()).padStart(2, '0')}`;
  }

  private appOptions(): SelectOption[] {
    return ['全部应用'].concat(this.apps).map((app: string): SelectOption => ({ value: app }));
  }

  private setRouteFilter(value: string): void {
    this.routeFilter = value;
    this.refresh();
  }

  private destinationDomain(destination: string): string {
    const host = SiteRoutingPolicy.normalize(destination.replace(/:\d+$/, ''));
    return SiteRoutingPolicy.domainError(host).length === 0 ? host : '';
  }

  private async copyDestination(value: string): Promise<void> {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, value);
      await pasteboard.getSystemPasteboard().setData(data);
      promptAction.showToast({ message: '已复制' });
    } catch (_error) {
      promptAction.showToast({ message: '复制失败，请重试' });
    }
  }

  private async openRowActions(row: RouteLogRecord): Promise<void> {
    if (this.rowActionsOpen || row.destination.length === 0) { return; }
    this.rowActionsOpen = true;
    const domain = this.destinationDomain(row.destination);
    const profileId = row.profileId || ProfileRepository.currentId();
    const canEdit = domain.length > 0 && profileId.length > 0 && ProfileRepository.exists(profileId);
    const menu: promptAction.ActionMenuOptions = {
      title: domain || row.destination,
      buttons: [{ text: domain.length > 0 ? '复制域名' : '复制地址', color: $r('app.color.ui_text_blue') }]
    };
    if (canEdit) {
      menu.buttons.push({ text: row.profileId.length > 0 ? '编辑此域名的规则' : '编辑当前订阅的域名规则',
        color: $r('app.color.ui_text_blue') });
    }
    const detailsIndex = menu.buttons.length;
    menu.buttons.push({ text: '查看这条命中的详情', color: $r('app.color.ui_text_blue') });
    try {
      const reply = await promptAction.showActionMenu(menu);
      if (reply.index === 0) { await this.copyDestination(domain || row.destination); }
      if (reply.index === detailsIndex) {
        await promptAction.showDialog({
          title: domain || row.destination,
          message: await ActiveRuleInspector.observed(row),
          buttons: [{ text: '关闭', color: $r('app.color.ui_text_blue') }]
        });
      }
      if (reply.index === 1 && canEdit) {
        try {
          await this.getUIContext().getRouter().pushUrl({
            url: 'pages/SubscriptionRulesPage', params: { profileId: profileId, initialDomain: domain }
          });
        } catch (_error) {
          promptAction.showToast({ message: '无法打开规则编辑，请重试' });
        }
      }
    } catch (_dismissed) {
      // Cancel leaves the live log unchanged.
    } finally {
      this.rowActionsOpen = false;
    }
  }

  @Builder
  SortMenu() {
    Menu() {
      MenuItem({ content: '最新在前' }).selectIcon(true).selected(this.newestFirst)
        .onClick((): void => { this.newestFirst = true; this.refresh(); })
      MenuItem({ content: '最早在前' }).selectIcon(true).selected(!this.newestFirst)
        .onClick((): void => { this.newestFirst = false; this.refresh(); })
    }
  }

  @Builder
  FilterMenu() {
    Menu() {
      MenuItem({ content: '全部连接' }).selectIcon(true).selected(this.routeFilter === '')
        .onClick((): void => this.setRouteFilter(''))
      MenuItem({ content: '代理' }).selectIcon(true).selected(this.routeFilter === 'proxy')
        .onClick((): void => this.setRouteFilter('proxy'))
      MenuItem({ content: '直连' }).selectIcon(true).selected(this.routeFilter === 'direct')
        .onClick((): void => this.setRouteFilter('direct'))
      MenuItem({ content: '已拦截' }).selectIcon(true).selected(this.routeFilter === 'blocked')
        .onClick((): void => this.setRouteFilter('blocked'))
      MenuItem({ content: '连接失败' }).selectIcon(true).selected(this.routeFilter === 'failed')
        .onClick((): void => this.setRouteFilter('failed'))
    }
  }

  private async openAppHistory(): Promise<void> {
    try {
      await this.getUIContext().getRouter().pushUrl({
        url: 'pages/RouteLogsPage',
        params: { appBundle: this.targetBundle, appLabel: this.targetLabel,
          appVpnRoute: this.targetBypassedAtOpen ? 'bypass' : '' }
      });
    } catch (_error) {
      promptAction.showToast({ message: '无法打开历史日志，请重试' });
    }
  }

  @Builder
  LogMenu() {
    Menu() {
      if (this.appSample) {
        MenuItem({ content: '查看应用历史日志' }).onClick((): void => { this.openAppHistory(); })
      }
      MenuItem({ content: this.recording ? '停止日志记录' : this.appSample ? '再采集 15 秒' : '启用日志记录' })
        .onClick((): void => this.toggle())
      MenuItem({ content: '清空日志' }).enabled(this.hasRecords)
        .onClick((): void => { this.capture.clear(); this.refresh(); })
      MenuItem({ content: '导出脱敏日志' }).enabled(this.count > 0)
        .onClick((): void => { this.exportLogs(); })
      MenuItem({ content: '导出原始日志' }).enabled(this.count > 0)
        .onClick((): void => { this.exportLogs(true); })
      MenuItem({ content: '排序', builder: this.SortMenu })
      MenuItem({ content: '筛选', builder: this.FilterMenu })
    }
  }

  @Builder
  CaptureScopeButton(title: string, all: boolean) {
    Button(title, { type: ButtonType.Normal }).height(30).fontSize(12)
      .padding({ left: 12, right: 12 }).borderRadius(10)
      .fontColor(this.allCaptures === all ? TunBoxColors.textOnPrimaryFor(this.themeRevision)
        : TunBoxTextColors.secondaryFor(this.themeRevision))
      .backgroundColor(this.allCaptures === all ? TunBoxColors.primaryFor(this.themeRevision)
        : TunBoxColors.surfaceCard(this.themeRevision))
      .accessibilityText(title + '记录')
      .onClick((): void => {
        if (this.allCaptures !== all) {
          this.allCaptures = all;
          this.refresh();
        }
      })
  }

  private hasBundleIdentity(process: string): boolean {
    const separator = process.indexOf(':');
    return AppRoutingPolicy.isBundleName(separator < 0 ? process : process.substring(0, separator));
  }

  private sourceText(row: RouteLogRecord): string {
    if (this.appSample && !this.hasBundleIdentity(row.app)) { return '来源未确认'; }
    if (row.app.length > 0) {
      return matchRouteLogApp(row, this.targetBundle) === RouteLogAppMatch.PACKAGE
        ? this.targetLabel + ' · 包名匹配' : row.app;
    }
    const hint = routeLogDomainHint(row.destination);
    if (hint !== undefined) { return hint.label + ' · 域名关联'; }
    return this.targetBundle.length > 0 ? '来源未识别' : '';
  }

  private rowMeta(row: RouteLogRecord): string {
    const source = this.sourceText(row);
    return this.timeLabel(row.receivedAt) + ' · ' + row.network + (source.length > 0 ? ' · ' + source : '');
  }

  private emptyLogText(): string {
    if (this.appSample && this.keyword.length === 0 && this.routeFilter.length === 0) {
      if (!this.sampleHasStarted) { return this.recording ? '等待日志流就绪' : '本次未开始采集'; }
      return this.recording ? '等待新的连接' : '本次没有采集到连接';
    }
    if (this.targetBundle.length > 0 && this.relatedOnly) {
      return '暂无可关联的连接。可以切换到「全部连接」按域名查找。';
    }
    if (this.keyword.length > 0 || this.selectedApp.length > 0 || this.routeFilter.length > 0) {
      return '没有符合筛选条件的连接';
    }
    return this.recording ? '暂无经过 TunboxSub 的新连接' : this.allCaptures ? '暂无日志记录' : '本次没有记录';
  }

  @Builder
  AppScopeButton(title: string, related: boolean) {
    Button(title, { type: ButtonType.Normal }).height(34).fontSize(12)
      .fontColor(this.relatedOnly === related ? TunBoxColors.textOnPrimaryFor(this.themeRevision)
        : TunBoxTextColors.secondaryFor(this.themeRevision))
      .backgroundColor(this.relatedOnly === related ? TunBoxColors.primaryFor(this.themeRevision)
        : TunBoxColors.surfaceCard(this.themeRevision))
      .accessibilityText(this.relatedOnly === related ? title + '，已选中' : title)
      .onClick((): void => {
        if (this.relatedOnly !== related) { this.relatedOnly = related; this.refresh(); }
      })
  }

  @Builder
  LogRow(row: RouteLogRecord) {
    Column({ space: 5 }) {
      Row({ space: 8 }) {
        Text(row.destination)
          .fontSize(14).fontWeight(FontWeight.Medium).layoutWeight(1)
          .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
        Text(this.routeLabel(row))
          .fontSize(11).fontWeight(FontWeight.Medium)
          .fontColor(row.failed ? TunBoxColors.danger : TunBoxColors.primaryFor(this.themeRevision))
      }.width('100%').alignItems(VerticalAlign.Center)
      Text(row.route === 'GLOBAL' ? '节点未确认' : row.route)
        .fontSize(12).fontColor(TunBoxTextColors.primaryFor(this.themeRevision)).width('100%')
      Text(this.rowMeta(row))
        .fontSize(11).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision)).width('100%')
      if (row.rule.length > 0) {
        Text(row.rule).fontSize(11)
          .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision)).width('100%')
      }
    }
    .width('100%').padding(12).borderRadius(TunBoxGeometry.cardRadius)
    .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
    .gesture(LongPressGesture().onAction((): void => { this.openRowActions(row); }))
  }

  @Builder
  LogFeed() {
    if (this.targetBundle.length > 0) {
      Text(this.targetLabel).fontSize(14).fontWeight(FontWeight.Medium).width('100%')
        .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
      if (this.targetBypassedAtOpen) {
        Text(this.appSample ? '打开日志时，该应用绕过 VPN。采集只记录经过 VPN 的连接。'
          : '打开日志时，该应用绕过 VPN。下方记录可能来自其他应用或较早的连接。')
          .fontSize(11).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision)).width('100%')
      }
      if (this.appSample) {
        Text('采集经过 VPN 的新连接。来源未确认的记录可能包含后台流量。')
          .fontSize(11).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision)).width('100%')
      } else {
        Row({ space: 7 }) {
          this.AppScopeButton('相关连接', true)
          this.AppScopeButton('全部连接', false)
        }.width('100%')
        Text(this.relatedOnly
          ? '优先按包名匹配，已知服务域名会标记「域名关联」。'
          : '当前查看所有应用的连接，可按域名或包名查找。')
          .fontSize(11).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision)).width('100%')
      }
    }
    TextInput({ text: this.keyword, placeholder: '搜索域名、IP 或应用' })
      .height(40).width('100%').fontSize(13)
      .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
      .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
      .onChange((value: string): void => { this.keyword = value; this.refresh(); })
    Row() {
      if (this.targetBundle.length === 0 && this.apps.length > 0) {
        Select(this.appOptions())
          .selected(this.selectedApp.length === 0 ? 0 : this.apps.indexOf(this.selectedApp) + 1)
          .value(this.selectedApp || '全部应用')
          .accessibilityText('按应用筛选')
          .onSelect((index: number): void => {
            this.selectedApp = index > 0 ? this.apps[index - 1] : '';
            this.refresh();
          })
      }
      if (this.routeFilter.length > 0) {
        Button('清除出站筛选').fontSize(11).height(30)
          .onClick((): void => this.setRouteFilter(''))
      }
      Blank()
      Text(this.omitted > 0 ? `${this.count} 条 · 已移除最早 ${this.omitted} 条` : `${this.count} 条`)
        .fontSize(11).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
    }.width('100%')

    if (this.interruptions > 0) {
      Text('本范围内有 ' + this.interruptions + ' 次采集中断，部分连接可能缺失。')
        .fontSize(11).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision)).width('100%')
    }
    if (this.count > 0) {
      List({ space: 6 }) {
        LazyForEach(this.results, (row: RouteLogRecord) => {
          ListItem() {
            if (row.interrupted) {
              Text(this.timeLabel(row.receivedAt) + ' · 采集中断，期间记录可能缺失')
                .width('100%').padding(10).fontSize(12)
                .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
            } else {
              this.LogRow(row)
            }
          }
        }, (row: RouteLogRecord): string => `${row.id}|${row.route}`)
      }.layoutWeight(1).width('100%').scrollBar(BarState.Auto)
    } else {
      Text(this.emptyLogText())
        .width('100%').textAlign(TextAlign.Center).padding({ top: 30 }).fontSize(13)
        .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
    }
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      Column()
        .width('100%').height('100%')
        .linearGradient({ angle: 180,
          colors: [[TunBoxColors.bgGradientStart(this.themeRevision), 0.0],
            [TunBoxColors.bgGradientEnd(this.themeRevision), 1.0]] })
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])

      Column() {
        TopNavBar({ title: this.appSample ? '15 秒日志采集' : '实时日志', hasBack: true }) {
          Row({ space: 6 }) {
            Button(this.recording ? '停止记录' : this.appSample ? '再采集 15 秒' : '启用日志')
              .fontSize(12).height(34).backgroundColor(TunBoxColors.primaryFor(this.themeRevision))
              .onClick((): void => this.toggle())
            Button({ type: ButtonType.Circle }) {
              Image($r('app.media.ic_more')).width(18).height(18)
                .fillColor(TunBoxTextColors.primaryFor(this.themeRevision))
            }
            .width(36).height(36).backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
            .accessibilityText('更多日志操作')
            .bindMenu(this.LogMenu)
          }
        }
        Column({ space: 10 }) {
          Row({ space: 8 }) {
            Text(this.statusText() + (this.recording && this.appSample && this.sampleHasStarted
              ? ' · 剩余 ' + this.sampleSeconds + ' 秒'
              : this.recording && !this.appSample && this.remainingMinutes > 0
                ? ' · 剩余 ' + this.remainingMinutes + ' 分钟' : ''))
              .layoutWeight(1).fontSize(11)
              .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
            if (this.phase === 'retrying') {
              Button('重试日志').fontSize(11).height(30).onClick((): void => this.capture.refresh())
            }
          }.width('100%')

          if (!this.appSample) {
            Row({ space: 7 }) {
              this.CaptureScopeButton('本次', false)
              this.CaptureScopeButton('全部', true)
            }.width('100%')
          }

          this.LogFeed()

        }
        .width('100%').layoutWeight(1)
        .padding({ left: TunBoxGeometry.pagePadding, right: TunBoxGeometry.pagePadding, top: 8, bottom: 16 })
      }
      .width('100%').height('100%')
    }
    .width('100%').height('100%')
  }
}

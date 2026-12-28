
import { CheckIds, HealthStatus, LinkHealthItem, runLinkHealthCheck } from '../commons/services/LinkHealthChecker';
import { OrchestratorHealthProbes } from '../commons/services/OrchestratorHealthProbes';
import { ProfileProxyChainStore } from '../commons/services/ProfileProxyChainStore';
import { ProfileRepository } from '../commons/tunbox/ProfileRepository';
import { RouteSwitch } from '../commons/services/RouteSwitch';
import { formProvider } from '@kit.FormKit';
import { FormRouteBinding, ROUTE_FORM_NAME } from '../commons/services/FormRouteBinding';
import { ProxyChainActivation } from '../commons/services/ProxyChainActivation';
import { RouteLogCapture } from '../commons/services/RouteLogCapture';
import { ManualBackupPolicy } from '../commons/services/ManualBackupPolicy';
import { CoreCatalogService } from '../commons/tunbox/CoreCatalogService';
import { ManualBackupRecovery } from '../commons/services/ManualBackupRecovery';
import { ManualBackupDialog } from '../components/ManualBackupDialog';
import { ConnectionTimeline } from '../commons/services/ConnectionTimeline';
import { ConnectionTimelineDialog } from '../components/ConnectionTimelineDialog';
/**
 * HomePage —— TunBox 主页（严格对齐《TunBox-UI重构笔记》§3.1 首页）
 * 布局：TopNavBar(TunBox + 主题按钮；备份入口已迁到设置页) → 天体轨域启动按钮(CelestialPowerOrb 320/280/200，
 *      2026-10-17 用户按 stitch 设计稿重构，原 StatusRing 三层同心环下架；按钮内含当前节点名)
 *      → 公网 IP(启动按钮正下方) → 代理模式三段按钮(规则/全局/直连) → 订阅区块 → 错误条
 * 2026-10-17：规则模式卡片下架，三项迁入 SettingsPage（用户 batch-2）。
 * 后端：复用 ConnectionOrchestrator / SubscriptionService / SettingsService / LatencyController 全量逻辑（未改动）。
 */
import { router, promptAction, LengthMetrics } from '@kit.ArkUI';
import { UnifiedScheduler } from '../commons/services/UnifiedScheduler';
import { ConnEvent, ConnEventKind, ConnListener } from '../commons/services/ConnectionEvents';
import { window } from '@kit.ArkUI';
import { TunBoxColors, TunBoxGeometry, TunBoxMotion } from '../theme/TunBoxTokens';
import { TunBoxTextColors } from '../theme/TextColors';
import { TopNavBar } from '../components/TopNavBar';
import { CelestialPowerOrb } from '../components/CelestialPowerOrb';
import { SubscriptionSection } from '../components/SubscriptionSection';
import { TrafficStatsStore } from '../commons/services/TrafficStatsStore';
import { TabLifecycleBridge } from '../commons/utils/TabLifecycleBridge';
import { ConnectionOrchestrator, ConnState, ProxyModeApply } from '../commons/services/ConnectionOrchestrator';
import { ConnectionFailureKind, isBusyState } from '../commons/services/connection/ConnState';
import { SubscriptionService } from '../commons/services/SubscriptionService';
import { SettingsService } from '../commons/services/SettingsService';
import { PublicIpService } from '../commons/services/PublicIpService';
import { PublicIpInfo, AppDiagnostics } from '../commons/models/PublicIpInfo';
import { AppSettings, AutoSelectModes } from '../commons/models/AppSettings';
import { LatencyStoreBridge } from '../commons/services/LatencyStoreBridge';
import { FormStateSync } from '../commons/services/FormStateSync';
import { UiGuardian } from '../commons/services/UiGuardian';
import { DiagnosticsSheet } from '../widgets/DiagnosticsSheet';
import { AppLogger } from '../commons/utils/AppLogger';
import { ThemeService } from '../theme/ThemeService';
import { ProxyNode } from '../commons/models/ProxyNode';
import { NodeSortSnapshot } from '../commons/services/NodeSortPersistence';

const TAG = 'HomePage';
const EXIT_RECHECK_DELAYS_MS: number[] = [1200, 3000, 7500, 15000, 30000, 60000, 60000, 60000, 60000];
const EXIT_RECHECK_AGE_MS = 60000;
const EXIT_WARNING_FAILURES = 2;
const BACKUP_MONITOR_INTERVAL_MS = 60000;

@Component
export struct HomePage {
  /**
   * 节点切换版本号：主页订阅区块选完节点后自增，用来**立刻**刷新启动按钮内的节点名
   * （2026-10-28 用户报障：选完节点要等启动后才更新）。
   */
  @StorageLink('node_switch_revision') @Watch('onNodeSwitched') nodeSwitchRevision: number = 0;
  @StorageLink('smart_model_seq') @Watch('onNodeSwitched') smartModelSeq: number = 0;

  @State isConnected: boolean = false;
  @State isConnecting: boolean = false;
  /** 真实启动事务仍在准备或建连；不作为代理已就绪的依据。 */
  @State pendingStart: boolean = false;
  @State autoSelectMode: string = AutoSelectModes.MANUAL;
  @State selectionModeBusy: boolean = false;
  /** 点击立即显示连接中，等 VPN 确认后再显示已连接。 */
  @State startFeedback: boolean = false;
  @State pendingStop: boolean = false;
  @State isStopping: boolean = false;
  @State isRecovering: boolean = false;
  /** 页面准备阶段也必须可取消，避免订阅/节点查询晚到后重新启动。 */
  private startRequestSeq: number = 0;
  /**
   * 冷启动节点尚未就绪（订阅 hydrate / 首次刷新还没出节点）。
   * true 时启动按钮显示「节点加载中…」，用户点了也不能直接连 —— 否则
   * 立刻点启动会拿空/旧节点表生成配置，最后报「节点选择未生效」。
   */
  @State nodesLoading: boolean = true;
  /** 用户已在加载中点了启动：节点就绪后自动补一次连接（再点一次取消） */
  private pendingConnectAfterNodes: boolean = false;
  private nodeWatchTimer: number = -1;
  @State errorMessage: string = '';
  /**
   * 内核启动偏慢时的一句说明（空 = 不显示）。来源唯一：orchestrator.startupHint()。
   * 订阅自带规则集时内核启动期要联网加载，可能几十秒 —— 不说出来用户会以为卡死。
   */
  @State startHint: string = '';
  @State publicIp: string = '';
  @State publicIpRefreshing: boolean = false;
  @State private exitVerifiedAt: number = 0;
  @State private connectionIssue: string = '';
  @State private checkingConnection: boolean = false;
  @State private repairingConnection: boolean = false;
  @State publicIpError: string = '';
  @State private exitProbeFailures: number = 0;
  @State private backupLabel: string = '';
  @State private canRestorePrimary: boolean = false;
  @State private backupBusy: boolean = false;
  private backupTimer: number = -1;
  private backupAttemptAt: number = 0;
  private backupDialogLoading: boolean = false;
  private backupSwitchedAutomatically: boolean = false;
  private backupDialog?: CustomDialogController;
  private timelineDialog?: CustomDialogController;
  private exitWarningRecorded: boolean = false;
  /**
   * 公网 IP 查询代次（2026-10-19 稳定性）。
   * 每次 refreshPublicIp 自增；回调只在「自己仍是最新一次」时写 UI。
   * 详见 refreshPublicIp 的注释 —— 这是 0.4.0「取不到公网 IP」的直接修复。
   */
  private ipQuerySeq: number = 0;
  /**
   * 自动重连后的出口 IP 补齐定时器（2026-10-28）。
   * 详见 schedulePublicIpRecover 的注释 —— 修「换订阅/换节点自动重连后 IP 不显示」。
   */
  private ipRecoverTimer: number = -1;
  private ipRecoverTries: number = 0;
  @State currentNodeName: string = '';
  @StorageLink('route_log_minutes') private routeLogMinutes: number = 0;
  @StorageLink('route_switch_status') private routeSwitchStatus: string = '';
  @State activeProxyChainEntry: string = '';
  @State connectedExit: string = '';
  @State private selectionContext: string = '';
  private selectionContextKey: string = '';
  @State showDiagnostics: boolean = false;
  @State diagData: AppDiagnostics | null = null;
  @State proxyMode: string = 'rule';
  private proxyModeRequest: number = 0;
  @StorageLink('theme_revision') themeRevision: number = 0;
  @StorageLink('public_ip_revision') @Watch('onPublicIpRevision') publicIpRevision: number = 0;
  @StorageLink('vpn_request_seq') @Watch('onVpnRequest') vpnRequestSeq: number = 0;
  @StorageLink('route_card_seq') @Watch('onRouteCardRequest') private routeCardSeq: number = 0;
  @Prop updateVersion: string = '';
  onOpenUpdate: () => void = () => {};
  onDismissUpdate: () => void = () => {};
  @State private pageReady: boolean = false;
  @State private addSubscriptionRequest: number = 0;
  @State private refreshSubscriptionRequest: number = 0;
  @State private missingConnectionTarget: boolean = false;
  private bootstrapTask: Promise<void> | null = null;
  private pageMounted: boolean = false;
  private switchingRouteCard: boolean = false;
  /** 宿主（MainPage）「重新展示」通知桥：替代 @Entry 页面的 onPageShow（见 TabLifecycleBridge） */
  shownBridge?: TabLifecycleBridge;
  onOpenNodes: () => void = () => {};
  private orchestrator: ConnectionOrchestrator = ConnectionOrchestrator.instance();
  private subs: SubscriptionService = SubscriptionService.instance();
  private settings: AppSettings = new AppSettings();
  private readonly connectionListener: () => void = (): void => {
    this.applyOrchestratorState();
    this.startHint = this.orchestrator.startupHint();
  };
  /** 类型化事件订阅（2026-10-27）：速率/出口/状态都走推送，页面不再自采样。 */
  private connEventsToken: number = -1;
  private readonly onConnEvent: ConnListener = (e: ConnEvent): void => {
    if (!this.pageMounted) { return; }
    if (e.kind === ConnEventKind.TRAFFIC) {
      // 速率/流量展示已全部迁到「数据」页（2026-10-28 用户要求：主页不再放信息卡）。
      // 这里只保留服务卡片（miniBar）消费的两个 AppStorage 速率信号。
      AppStorage.setOrCreate('mini_conn_up', e.upSpeed);
      AppStorage.setOrCreate('mini_conn_down', e.downSpeed);
      return;
    }
    if (e.kind === ConnEventKind.EXIT) {
      this.refreshDisplayNode();
      return;
    }
    // STATE：对齐整屏状态（含守护注册、miniBar、按钮态）
    this.applyOrchestratorState();
  };
  private listenerBound: boolean = false;
  /** 节点集变化监听（稳定引用，便于 aboutToDisappear 退订）。 */
  private readonly nodeSetListener: (reason: string) => void = (reason: string): void => {
    if (this.pageMounted && this.hasUsableNodes()) {
      this.onNodesBecameReady();
    }
  };

  aboutToAppear(): void {
    this.pageMounted = true;
    // 连接状态监听先于磁盘初始化绑定，避免恢复 UI 的异步窗口丢失状态变化。
    if (!this.listenerBound) {
      this.listenerBound = true;
      this.orchestrator.addListener(this.connectionListener);
      this.connEventsToken = this.orchestrator.subscribeConnEvents(this.onConnEvent);
    }
    if (this.shownBridge !== undefined) {
      this.shownBridge.setShowHandler((): void => { this.refreshForShown(); });
    }
    this.bootstrap();
  }

  /** 宿主通知的「重新展示」：已初始化时仅刷新轻量运行态。 */
  refreshForShown(): void {
    if (!this.pageReady) {
      this.bootstrap();
      return;
    }
    this.applyOrchestratorState();
    this.onRouteCardRequest();
    if (this.isConnected && !this.publicIpRefreshing && this.ipRecoverTimer < 0
      && (this.publicIp.length === 0 || this.exitProbeFailures > 0
        || Date.now() - this.exitVerifiedAt >= EXIT_RECHECK_AGE_MS)) {
      this.recheckExit('home-shown');
    }
  }

  private async onRouteCardRequest(): Promise<void> {
    if (!this.pageReady || !this.pageMounted || this.switchingRouteCard) { return; }
    const id = AppStorage.get<string>('pending_route_card') ?? '';
    if (id.length === 0) { return; }
    AppStorage.setOrCreate('pending_route_card', '');
    this.switchingRouteCard = true;
    try {
      const form = await formProvider.getPublishedRunningFormInfoById(id);
      if (form.formName !== ROUTE_FORM_NAME) { return; }
      const context = getContext(this) as Context;
      const choice = FormRouteBinding.read(context, id);
      const sub = this.subs.subscriptions.find(item => item.id === choice.profileId);
      if (sub === undefined || !sub.enabled || !ProfileRepository.exists(sub.id)) {
        throw new Error('卡片绑定的订阅已不可用，请重新绑定');
      }
      await this.orchestrator.restoreKilledSession(context);
      await RouteSwitch.run(sub.name, sub.id, this.subs, this.orchestrator, async attempt => {
        if (attempt.connected && this.orchestrator.appliedProfile() === sub.id) { return; }
        await ProfileRepository.setCurrent(sub.id, true);
        const node = await this.subs.resolveConnectionTarget();
        if (node === null || node.subscriptionId !== sub.id) {
          throw new Error('该订阅暂无可用节点，请在 App 内检查设置');
        }
        attempt.assertCurrent();
        UiGuardian.clearExternalCancelSuppression();
        const connected = attempt.connected
          ? await this.orchestrator.reconnectWithNode(node, this.subs, 'bound-route-card')
          : await this.orchestrator.connect(node, this.subs);
        if (!connected || this.orchestrator.appliedProfile() !== sub.id) {
          throw new Error(this.orchestrator.lastError || '卡片线路未能生效');
        }
      });
      promptAction.showToast({ message: '正在使用 ' + sub.name });
    } catch (error) {
      promptAction.showToast({ message: (error as Error).message || '卡片线路切换未完成' });
    } finally {
      this.switchingRouteCard = false;
      if ((AppStorage.get<string>('pending_route_card') ?? '').length > 0) { this.onRouteCardRequest(); }
    }
  }

  aboutToDisappear(): void {
    this.invalidatePublicIpQueries();
    this.pageMounted = false;
    this.stopBackupMonitor();
    this.backupDialog?.close();
    this.timelineDialog?.close();
    this.pageReady = false;
    this.stopNodeReadinessWatch();
    if (this.pendingConnectAfterNodes) {
      this.pendingConnectAfterNodes = false;
      this.startRequestSeq++;
      this.startFeedback = false;
      this.syncMiniConnectionState();
    }
    this.stopPublicIpRecover();
    SubscriptionService.offNodeSetChanged(this.nodeSetListener);
    if (this.shownBridge !== undefined) {
      this.shownBridge.setShowHandler(null);
    }
    if (this.connEventsToken >= 0) {
      this.orchestrator.unsubscribeConnEvents(this.connEventsToken);
      this.connEventsToken = -1;
    }
    if (this.listenerBound) {
      this.orchestrator.removeListener(this.connectionListener);
      this.listenerBound = false;
    }
  }

  private knownNodeNames(): string[] {
    return this.subs.nodes.map((n: ProxyNode): string => n.name);
  }


  private applyOrchestratorState(): void {
    // 卡片/快捷方式在页面准备期间发来停止，也必须作废尚未调用 connect 的启动。
    if (this.orchestrator.state === ConnState.DISCONNECTING
      && (this.startFeedback || this.pendingConnectAfterNodes || this.pendingStart)) {
      this.startRequestSeq++;
      this.startFeedback = false;
      this.pendingConnectAfterNodes = false;
      this.pendingStart = false;
      this.stopNodeReadinessWatch();
      this.syncMiniConnectionState();
    }
    const wasConnected: boolean = this.isConnected;
    this.isConnected = this.orchestrator.state === ConnState.CONNECTED;
    if (this.isConnected) { this.missingConnectionTarget = false; }
    // 连接状态翻转时作废在飞的 IP 查询（2026-10-19 稳定性）：
    // 出口从「本机宽带」变成「代理」或反过来，旧查询的结论对新状态无意义；
    // 若让它晚到并写 UI，就会出现「刚连上显示的还是直连 IP / 刚断开显示代理 IP」。
    // 代次递增后，旧回调的结果会被 refreshPublicIp 直接丢弃。
    if (wasConnected !== this.isConnected) {
      this.invalidatePublicIpQueries();
      this.publicIp = '';
      this.exitVerifiedAt = 0;
      this.connectionIssue = '';
      this.publicIpError = '';
      this.stopPublicIpRecover();
    }
    // 首页、桌面卡片和自动重连共享已确认的连接事件。出口查询与连接收尾并行。
    if (!wasConnected && this.isConnected && this.pageMounted) {
      this.proxyMode = this.orchestrator.currentProxyMode(this.proxyMode);
      this.refreshPublicIp('vpn-connected');
      this.schedulePublicIpRecover();
    }
    // App 内手动连接路径的会话守护：连接成功注册 dataTransfer 连续任务（防杀），
    // 断开/失败释放。幂等，状态重复同步不会重复注册/释放。
    // 2026-10-19 保活整改：RECOVERING（内核被系统回收后的自愈/重连窗口）**不释放**。
    // 真机取证：原实现一旦进入非 CONNECTED 就 release，导致 VPN 进程被
    // LowMemoryKill 回收后守护立即撤销，后台彻底失去驻留凭证、再也拉不回来
    // （必须用户手动重进 App）。用户意图仍为连接时必须保持守护。
    if (this.isConnected && !UiGuardian.isRegistered()) {
      UiGuardian.engage(getContext(this) as Context, async (): Promise<boolean> => {
        const authority = await this.orchestrator.authorityState();
        return authority.connected && authority.desiredConnected;
      }).catch((): void => {});
    } else if (!this.isConnected && (UiGuardian.isRegistered() || UiGuardian.isWatching())
      && this.orchestrator.state !== ConnState.CONNECTING
      && this.orchestrator.state !== ConnState.DISCONNECTING
      && this.orchestrator.state !== ConnState.RECOVERING) {
      UiGuardian.release(getContext(this) as Context).catch((): void => {});
    }
    this.isStopping = this.orchestrator.state === ConnState.DISCONNECTING;
    this.isRecovering = this.orchestrator.state === ConnState.RECOVERING;
    this.isConnecting = isBusyState(this.orchestrator.state);
    this.syncMiniConnectionState();
    this.errorMessage = this.missingConnectionTarget && !this.isConnected ? '暂无可用节点' : this.orchestrator.lastError;
    this.refreshDisplayNode();
  }

  private syncMiniConnectionState(): void {
    AppStorage.setOrCreate('mini_conn_connected', this.isConnected);
    AppStorage.setOrCreate('mini_conn_connecting',
      this.pendingStop || (!this.isConnected && (this.isConnecting || this.startFeedback)));
    AppStorage.setOrCreate('mini_conn_node', this.orchestrator.currentNodeName());
  }

  /** 订阅区块切换节点后刷新按钮内节点名（无需等连接） */
  onNodeSwitched(): void {
    if (this.nodeSwitchRevision <= 0) {
      return;
    }
    this.refreshDisplayNode();
  }

  private isDarkTheme(_revision: number): boolean {
    return ThemeService.isDark();
  }

  private async toggleTheme(): Promise<void> {
    await ThemeService.toggle();
    const mainWindow = AppStorage.get<window.Window>('main_window');
    if (mainWindow !== undefined) {
      await ThemeService.syncSystemBars(mainWindow);
    }
  }

  private bootstrap(): Promise<void> {
    if (this.bootstrapTask !== null) { return this.bootstrapTask; }
    const task: Promise<void> = this.bootstrapImpl();
    this.bootstrapTask = task;
    task.finally((): void => {
      if (this.bootstrapTask === task) { this.bootstrapTask = null; }
    }).catch((): void => {});
    return task;
  }

  private async bootstrapImpl(): Promise<void> {
    const ctx = getContext(this) as Context;
    this.orchestrator.init(ctx);
    if (!this.listenerBound) {
      this.listenerBound = true;
      this.orchestrator.addListener(this.connectionListener);
    }
    await SettingsService.init(ctx);
    // 数据页流量记账：App 级每秒 tick（不依赖「数据」页是否被打开）
    await TrafficStatsStore.init(ctx);
    TrafficStatsStore.startAccounting();
    await this.subs.init(ctx);
    this.settings = await SettingsService.load();
    AppStorage.setOrCreate('reduce_motion', this.settings.reduceMotion);
    // 冷启动兜底：把当前订阅上次手动选的节点还原成生效偏好。
    // 否则「切到别家订阅再切回来」时全局偏好仍指向别家节点，首页/连接会掉到
    // 该订阅第一个节点（用户感知为随机选点）。
    await this.subs.restoreRememberedNodeForCurrentProfile();
    this.settings = await SettingsService.load();
    // 冷启动节点就绪看门狗：未就绪时启动按钮显示「节点加载中…」，
    // 避免用户秒点启动时拿空/旧节点表去生成配置（报「节点选择未生效」）。
    this.startNodeReadinessWatch();
    this.applyOrchestratorState();
    this.pageReady = true;
    // ── 测速结论恢复：**新真源**（LatencyStore，字段级落盘）────────────
    //
    // 旧形态是「进程内 Map」+「落盘 nodeSortSnapshot」两份源，冷启动时旧快照能把
    // 进程内更新的结论盖掉（用户：刚测出来是好的，重启后又变超时）。
    // 现在落盘结论只认 LatencyStore，恢复遵守「无记录或更新才覆盖」。
    //
    // 旧快照降级为**一次性迁移源**：老装机升级后第一次启动时把里面的结论搬进
    // 新仓（字段级），此后一律走新仓。
    await LatencyStoreBridge.ensureStore(ctx);
    const restored: string[] = await LatencyStoreBridge.restoreFromStore();
    if (restored.length === 0) {
      const latencySnapshot = NodeSortSnapshot.fromJsonText(this.settings.nodeSortSnapshot);
      if (latencySnapshot !== null) {
        const legacyNames: string[] = [];
        for (const rec of latencySnapshot.records) {
          if (rec.latency !== -2) {
            // 恢复**上一轮**的结论：必须带失败分类与真实时间戳。
            // 2026-10-20 真机反馈「刚打开软件还没测速就显示超时，测完发现节点是好的」
            // ——旧写法 `LatencyStoreBridge.set(rec.name, rec.latency)` 丢掉分类、
            // 并用 Date.now() 盖时间戳，把旧失败伪装成本次刚测出来的红「超时」。
            LatencyStoreBridge.restore(rec.name, rec.latency, rec.failKind, latencySnapshot.testedAt);
            legacyNames.push(rec.name);
          }
        }
        // 一次性迁移进新仓：迁移后旧快照不再是真源
        await LatencyStoreBridge.persistConclusions(legacyNames);
      }
    }
    LatencyStoreBridge.flushNow();
    // 会话接管由编排器统一校验代次；页面不得用异步读到的旧快照改写连接态。
    await this.orchestrator.restoreKilledSession(ctx);
    if (!this.pageMounted) { return; }
    this.proxyMode = this.orchestrator.currentProxyMode(this.settings.proxyMode);
    // CONNECTED 状态触发隧道出口查询；冷启动时没有 VPN 会话则不查询。
    // ── 冷启 DoH 预热：2026-10-19 **已移除**（稳定性回退）────────────────────
    //
    // 0.4.0 在这里加过一段 fire-and-forget 的 `DoHResolver.resolveMany(全部节点域名,
    // 6000, priority)`：16 个 worker 并发发 HTTPS 到 doh.pub / alidns，预算 6s。
    // 目的是把首连的 DoH 等待挪到「开应用的空闲时间」。实测/复盘后确认它有害：
    //   ① 它与上面那次**公网 IP 查询**必然重叠（预热预算 6s > ip-api 连接超时 5s），
    //      在移动数据/弱网/多订阅（实测 111 节点 → 58 个唯一域名）下把 ip-api 的
    //      连接握手挤到超时；ip-api 失败无重试，随后就被下一次成功结果之外的
    //      失败结果覆盖成「获取失败」。
    //   ② 预热产物大部分被「短 TTL 不 pin」策略丢弃（见 DoHResolver 文件头），
    //      实际收益远小于设计预期。
    //   ③ 每次回到首页（未连接时）都会重跑，弱网下形成持续后台流量。
    // 稳定性优先：预热整体删除，首连的 DoH 等待回到连接路径内（预算已恢复 6000ms，
    // 与 0.3.3 一致）。若将来要恢复预热，必须满足：延后到首屏之后 ≥3s、worker ≤4、
    // 只预热当前订阅、且与公网 IP 查询串行。
    if (!this.pageMounted) { return; }
    this.pageReady = true;
    this.refreshForShown();
    this.consumeVpnRequest();
  }

  onPublicIpRevision(): void {
    if (!this.pageReady) {
      return;
    }
    // 2026-10-28 用户报障：自动重连后启动按钮上不再显示公网 IP，必须手动断开重连才恢复。
    // 旧实现在 publicIpRefreshing 为真时直接 return，把这次刷新意图**丢掉**；
    // 而自动重连时正好有一次查询在飞是常态 → revision 被吞，IP 区从此空白。
    // 现在照常发起（代次自增会作废在飞那次），失败/空结果由 schedulePublicIpRecover 兜底。
    this.stopPublicIpRecover();
    this.publicIp = '';
    this.exitVerifiedAt = 0;
    this.connectionIssue = '';
    this.refreshPublicIp('node-switched', true).catch((): void => {});
    this.schedulePublicIpRecover();
  }

  private shouldRecheckExit(): boolean {
    return this.pageMounted && this.isConnected && !this.pendingStop
      && (this.publicIp.length === 0 || this.exitProbeFailures > 0);
  }

  private recheckExit(trigger: string): void {
    if (!this.pageMounted || !this.isConnected || this.publicIpRefreshing || this.pendingStop) { return; }
    this.stopPublicIpRecover();
    this.refreshPublicIp(trigger).finally((): void => { this.schedulePublicIpRecover(); });
  }

  /** Retry the current exit while a short upstream outage clears. */
  private schedulePublicIpRecover(): void {
    if (!this.shouldRecheckExit() || this.ipRecoverTimer >= 0
      || this.ipRecoverTries >= EXIT_RECHECK_DELAYS_MS.length) { return; }
    const delay = this.publicIpRefreshing ? EXIT_RECHECK_DELAYS_MS[0] : EXIT_RECHECK_DELAYS_MS[this.ipRecoverTries];
    this.ipRecoverTimer = setTimeout((): void => {
      this.ipRecoverTimer = -1;
      if (!this.shouldRecheckExit()) { return; }
      if (this.publicIpRefreshing) {
        this.schedulePublicIpRecover();
        return;
      }
      this.ipRecoverTries++;
      this.refreshPublicIp('reconnect-recover').finally((): void => { this.schedulePublicIpRecover(); });
    }, delay);
  }

  private stopPublicIpRecover(): void {
    if (this.ipRecoverTimer >= 0) {
      clearTimeout(this.ipRecoverTimer);
      this.ipRecoverTimer = -1;
    }
    this.ipRecoverTries = 0;
  }

  onVpnRequest(): void {
    this.consumeVpnRequest();
  }

  private consumeVpnRequest(): void {
    if (!this.pageReady) {
      return;
    }
    const mode = AppStorage.get<string>('vpn_request_mode') ?? '';
    if (mode.length === 0) {
      return;
    }
    AppStorage.setOrCreate('vpn_request_mode', '');
    // 外部请求（卡片/快捷方式）= 显式用户操作：清除"用户主动停止后台任务"的抑制态
    UiGuardian.clearExternalCancelSuppression();
    if (mode === 'start') {
      this.startConnectionIfNeeded();
    } else if (mode === 'toggle') {
      this.toggleConnection();
    }
  }

  /** 连接入口的订阅就绪等待（冷启动 ~1.4s 内点连接时进程级 hydrate 可能未完成，
   *  提前解析节点会误报「暂无可用节点」；init 进程内记忆化，已加载立即返回） */
  private async awaitSubsReady(): Promise<void> {
    try {
      await this.subs.init(getContext(this) as Context);
    } catch (e) {
      AppLogger.warn(TAG, `subs hydration wait failed: ${AppLogger.errText(e)}`);
    }
  }

  /** 是否已经有可连接的节点集合（真实节点表或可用 profile 兜底） */
  private hasUsableNodes(): boolean {
    return this.subs.nodes.length > 0 || this.subs.hasUsableProfile();
  }

  /**
   * 冷启动节点就绪看门狗：最多等 20s，期间按钮显示「节点加载中…」。
   *
   * 订阅 auto-refresh 是后台并行的，没有回调能直接告诉首页「节点表已填充」；
   * 用 400ms 轮询比「等固定 2s」稳：就绪即放行，慢网也不会过早报空。
   * 就绪时若用户已经在加载中点了启动（pendingConnectAfterNodes），自动补连一次。
   */
  private startNodeReadinessWatch(): void {
    this.stopNodeReadinessWatch();
    // 已连接：无论节点表是否为空都不该把按钮打回「节点加载中」。
    if (this.isConnected || this.orchestrator.state === ConnState.CONNECTED) {
      this.nodesLoading = false;
      return;
    }
    if (this.hasUsableNodes()) {
      this.nodesLoading = false;
      return;
    }
    this.nodesLoading = true;
    const deadline: number = Date.now() + 20000;
    // 事件优先：节点集一变就放行（不再等下一次 tick）。
    SubscriptionService.onNodeSetChanged(this.nodeSetListener);
    this.nodeWatchTimer = UnifiedScheduler.every((): void => {
      if (this.hasUsableNodes()) {
        this.onNodesBecameReady();
        return;
      }
      if (Date.now() >= deadline) {
        this.nodesLoading = false;
        this.stopNodeReadinessWatch();
        if (this.pendingConnectAfterNodes) {
          this.pendingConnectAfterNodes = false;
          this.startRequestSeq++;
          this.startFeedback = false;
          this.syncMiniConnectionState();
          this.missingConnectionTarget = true; this.errorMessage = '暂无可用节点';
        }
      }
    }, 400);
  }

  /** 节点就绪：停看门狗 + 若用户在加载中点了启动则补连一次。 */
  private onNodesBecameReady(): void {
    this.nodesLoading = false;
    if (this.missingConnectionTarget) {
      this.missingConnectionTarget = false;
      this.errorMessage = '';
    }
    this.stopNodeReadinessWatch();
    if (this.pendingConnectAfterNodes) {
      this.pendingConnectAfterNodes = false;
      this.syncMiniConnectionState();
      // 继续原启动事务，不能再 toggle（第二次点击可能已取消，或已有真实连接）。
      this.completeConnectionStart(this.startRequestSeq);
    }
  }

  private stopNodeReadinessWatch(): void {
    if (this.nodeWatchTimer >= 0) {
      UnifiedScheduler.clear(this.nodeWatchTimer);
      this.nodeWatchTimer = -1;
    }
  }

  private async startConnectionIfNeeded(): Promise<void> {
    // 显式用户操作（快捷方式 start）：清除长时任务抑制态
    UiGuardian.clearExternalCancelSuppression();
    if (this.isConnecting || this.isConnected || this.pendingStart || this.pendingStop
      || this.pendingConnectAfterNodes) {
      return;
    }
    const request: number = ++this.startRequestSeq;
    // 第一个 await 之前完成整颗按钮的连接态反馈；出口 IP 留空直到真实代理就绪。
    this.startFeedback = true;
    this.syncMiniConnectionState();
    this.errorMessage = '';
    this.missingConnectionTarget = false;
    this.invalidatePublicIpQueries();
    this.publicIp = '';
    this.exitVerifiedAt = 0;
    this.connectionIssue = '';
    this.publicIpError = '';
    this.stopPublicIpRecover();
    AppLogger.info(TAG, `start feedback: connecting request=${request}`);
    // 冷启动快捷启动：节点未就绪时排队，就绪后由看门狗补连（不报节点未生效）。
    if (this.nodesLoading) {
      this.pendingConnectAfterNodes = true;
      this.startNodeReadinessWatch();
      if (this.nodesLoading) { return; }
      this.pendingConnectAfterNodes = false;
    }
    await this.completeConnectionStart(request);
  }

  private async completeConnectionStart(request: number): Promise<void> {
    if (request !== this.startRequestSeq) { return; }
    this.pendingStart = true;
    try {
      await this.awaitSubsReady();
      if (request !== this.startRequestSeq || this.isConnecting || this.isConnected) {
        return;
      }
      const node = await this.selectedNode();
      if (request !== this.startRequestSeq || this.isConnecting || this.isConnected) { return; }
      const context = getContext(this) as Context;
      if (node === null) {
        await FormStateSync.publish(context, FormStateSync.noNode());
        if (request !== this.startRequestSeq) { return; }
        this.missingConnectionTarget = true;
        this.errorMessage = '暂无可用节点';
        return;
      }
      FormStateSync.publish(context, FormStateSync.connecting(node.name)).catch((error: Error): void => {
        AppLogger.warn(TAG, `could not publish connecting state: ${AppLogger.errText(error)}`);
      });
      if (request !== this.startRequestSeq) { return; }
      const ok = await this.orchestrator.connect(node, this.subs);
      if (request !== this.startRequestSeq) { return; }
      await FormStateSync.publish(context,
        ok ? FormStateSync.connected(this.orchestrator.currentNodeName() || node.name) : FormStateSync.failed(node.name));
      if (request !== this.startRequestSeq) { return; }
      if (!ok && this.orchestrator.lastError.length > 0) {
        this.errorMessage = this.orchestrator.lastError;
      }
    } catch (e) {
      if (request !== this.startRequestSeq) { return; }
      this.errorMessage = this.orchestrator.lastError || `启动失败：${AppLogger.errText(e)}`;
      promptAction.showToast({ message: this.errorMessage });
      AppLogger.warn(TAG, this.errorMessage);
    } finally {
      if (request === this.startRequestSeq) {
        this.pendingStart = false;
        this.startFeedback = false;
        this.syncMiniConnectionState();
      }
    }
  }

  private async selectedNode(): Promise<ProxyNode | null> {
    return await this.subs.resolveConnectionTarget();
  }

  private async changeSelectionMode(mode: string): Promise<void> {
    if (this.selectionModeBusy || !this.pageReady || this.pendingStop || this.startFeedback || this.isConnecting) { return; }
    if (mode === AutoSelectModes.MANUAL) {
      // Choose from all configurations; the explicit node pick switches to manual.
      this.onOpenNodes();
      return;
    }
    if (this.autoSelectMode === AutoSelectModes.AUTO && SettingsService.peek()?.preferSmartSelection === false) {
      promptAction.showToast({ message: '正按当前配置的自动选择组测速选点' });
      return;
    }
    const profile = ProfileRepository.currentId();
    if (profile.length === 0 || !ProfileRepository.exists(profile)) {
      promptAction.showToast({ message: '请先选用一个订阅配置' });
      return;
    }
    this.selectionModeBusy = true;
    try {
      await RouteSwitch.run('自动选择', profile, this.subs, this.orchestrator, async attempt => {
        await ProxyChainActivation.clear(profile);
        attempt.assertCurrent();
        const restarted = await this.orchestrator.selectAutomaticSubscription(this.subs);
        if (attempt.connected && !restarted) { throw new Error('自动选择未能生效'); }
      });
      FormStateSync.reconcile(getContext(this) as Context).catch((): void => {});
    } catch (error) {
      promptAction.showToast({ message: AppLogger.errText(error) });
    } finally {
      this.refreshDisplayNode();
      this.selectionModeBusy = false;
    }
  }

  private refreshDisplayNode(): void {
    const settings = SettingsService.peek();
    if (settings !== null) { this.autoSelectMode = AutoSelectModes.normalize(settings.autoSelectMode); }
    // 与订阅页顶部概览卡共用同一条取值路径（orchestrator.displayNodeName），
    // 两处显示必然一致。旧实现在这里各算一套，订阅页那份按连接状态分叉 →
    // 未连接时显示「未选择」，与主页按钮不一致（2026-10-25 用户实锤）。
    // 统一读取口（2026-10-27）：不再传偏好参数，真源在内核侧。
    this.currentNodeName = this.orchestrator.getCurrentNodeName();
    this.activeProxyChainEntry = this.orchestrator.activeProxyChainEntry(this.currentNodeName);
    this.connectedExit = this.orchestrator.connectedExitLabel(this.currentNodeName);
    this.syncBackupMonitor();
    this.refreshSelectionContext(settings);
  }

  private refreshSelectionContext(settings: AppSettings | null): void {
    const profileId = (this.isConnected ? this.orchestrator.appliedProfile() : '') || ProfileRepository.currentId();
    const title = this.subs.subscriptions.find(sub => sub.id === profileId)?.name ?? '';
    const preferred = settings === null ? '' : AppSettings.rememberedPreferredNodeName(
      settings.automaticGroupNamesBySubscription, profileId);
    const parts = [profileId, title, this.autoSelectMode, preferred, String(settings?.preferSmartSelection === true),
      String(this.isConnected), this.activeProxyChainEntry, String(this.nodeSwitchRevision)];
    const key = JSON.stringify(parts);
    if (key === this.selectionContextKey) { return; }
    this.selectionContextKey = key;
    if (title.length === 0 || profileId.length === 0) {
      this.selectionContext = '';
      return;
    }
    if (this.activeProxyChainEntry.length > 0
      || (!this.isConnected && ProfileProxyChainStore.selectedPresetKey(profileId).length > 0)) {
      this.selectionContext = title + ' · 链式代理';
      return;
    }
    if (this.autoSelectMode === AutoSelectModes.MANUAL) {
      this.selectionContext = title + ' · 手动选点';
      return;
    }
    if (settings?.preferSmartSelection === true) {
      this.selectionContext = title + ' · Smart 智能选点';
      return;
    }
    this.selectionContext = title + ' · 自动选点';
    this.orchestrator.profileAutomaticGroup(profileId, preferred).then((name: string): void => {
      if (this.pageMounted && this.selectionContextKey === key && name.length > 0) {
        this.selectionContext = title + ' · ' + name;
      }
    }).catch((): void => {});
  }

  @Builder
  SelectionModeButton(mode: string, label: string) {
    Button(this.autoSelectMode === mode ? '✓ ' + label : label, { type: ButtonType.Normal })
      .constraintSize({ minHeight: 44 }).padding({ left: 12, right: 12 }).fontSize(13)
      .fontWeight(this.autoSelectMode === mode ? FontWeight.Bold : FontWeight.Medium)
      .fontColor(this.autoSelectMode === mode ? TunBoxColors.textOnPrimaryFor(this.themeRevision)
        : TunBoxTextColors.secondaryFor(this.themeRevision))
      .backgroundColor(this.autoSelectMode === mode ? TunBoxColors.primaryFor(this.themeRevision) : Color.Transparent)
      .borderRadius(6)
      .animation(TunBoxMotion.stateChange())
      .enabled(this.pageReady && !this.selectionModeBusy && !this.pendingStop && !this.startFeedback && !this.isConnecting)
      .accessibilityText(this.autoSelectMode === mode ? label + '选择，已选中' : label + '选择')
      .onClick((): void => { this.changeSelectionMode(mode); })
  }


  private failureAction(): string {
    if (this.isConnected) { return '查看诊断'; }
    const kind = this.missingConnectionTarget ? ConnectionFailureKind.SUBSCRIPTION : this.orchestrator.lastFailureKind;
    switch (kind) {
      case ConnectionFailureKind.SUBSCRIPTION: return this.subs.subscriptions.length > 0 ? '刷新订阅' : '添加订阅';
      case ConnectionFailureKind.NODE: return '更换节点';
      case ConnectionFailureKind.APP_ROUTING: return '检查应用分流';
      case ConnectionFailureKind.VPN_PERMISSION: return '重新连接';
      default: return '查看诊断';
    }
  }

  private runFailureAction(): void {
    switch (this.failureAction()) {
      case '添加订阅': this.addSubscriptionRequest++; break;
      case '刷新订阅': this.refreshSubscriptionRequest++; break;
      case '更换节点': this.onOpenNodes(); break;
      case '检查应用分流':
        this.getUIContext().getRouter().pushUrl({ url: 'pages/AppRoutingPage' })
          .catch((): void => { this.inspectConnection(); });
        break;
      case '重新连接': this.startConnectionIfNeeded(); break;
      default: this.inspectConnection(); break;
    }
  }

  private async inspectConnection(): Promise<void> {
    this.showDiagnostics = true;
    this.refreshDiagnostics();
    if (!this.isConnected || this.checkingConnection) { return; }
    this.checkingConnection = true;
    const route = this.connectedExit;
    const seq = this.ipQuerySeq;
    try {
      const report = await runLinkHealthCheck(new OrchestratorHealthProbes(this.orchestrator));
      if (!this.isConnected || this.connectedExit !== route || this.ipQuerySeq !== seq) { return; }
      const issue = report.items.find((item: LinkHealthItem): boolean => item.status === HealthStatus.FAIL
        && (item.id === CheckIds.TUN || item.id === CheckIds.CORE || item.id === CheckIds.DNS || item.id === CheckIds.EGRESS_IPV4));
      this.connectionIssue = issue === undefined ? '' : issue.id === CheckIds.EGRESS_IPV4 ? '出口连通测试失败' : issue.detail;
    } catch (_error) {
      this.refreshDiagnostics();
    } finally {
      this.checkingConnection = false;
    }
  }

  private async repairConnection(): Promise<void> {
    if (this.repairingConnection) { return; }
    this.repairingConnection = true;
    try {
      if (await this.orchestrator.restartIfConnected('home-connection-check')) {
        this.connectionIssue = '';
      } else {
        promptAction.showToast({ message: '连接尚未恢复，请重试' });
      }
    } catch (_error) {
      promptAction.showToast({ message: '连接尚未恢复，请重试' });
    } finally {
      this.repairingConnection = false;
    }
  }

  private stopBackupMonitor(): void {
    if (this.backupTimer >= 0) {
      clearInterval(this.backupTimer);
      this.backupTimer = -1;
    }
  }

  private syncBackupMonitor(): void {
    const settings = SettingsService.peek();
    const profile = ProfileRepository.currentId();
    const node = this.orchestrator.getCurrentConnectionTarget()?.nodeName ?? '';
    if (settings === null) {
      this.canRestorePrimary = false;
      this.backupLabel = '';
      this.stopBackupMonitor();
      return;
    }
    const sameProfile = settings.manualBackupProfileId === profile
      && settings.manualBackupNode.length > 0 && settings.autoSelectMode === AutoSelectModes.MANUAL;
    this.canRestorePrimary = sameProfile && this.isConnected && this.orchestrator.appliedProfile() === profile
      && settings.manualBackupNode === node;
    if (!this.canRestorePrimary) { this.backupSwitchedAutomatically = false; }
    this.backupLabel = this.canRestorePrimary
      ? (this.backupSwitchedAutomatically ? '主节点探测失败 · 已切备用' : '备用节点正在使用')
        + ' · 主节点 ' + settings.manualBackupPrimary
      : sameProfile ? '主节点 ' + settings.manualBackupPrimary + ' · 备用 ' + settings.manualBackupNode : '';
    if (!this.pageMounted || !this.isConnected
      || !ManualBackupPolicy.configured(settings, profile, node)) {
      this.stopBackupMonitor();
    } else if (this.backupTimer < 0) {
      this.backupTimer = setInterval((): void => {
        if (!this.backupBusy && this.ipRecoverTimer < 0) { this.recheckExit('manual-backup-monitor'); }
      }, BACKUP_MONITOR_INTERVAL_MS);
    }
  }

  private async chooseBackup(): Promise<void> {
    const settings = SettingsService.peek();
    const profile = ProfileRepository.currentId();
    if (settings === null || settings.autoSelectMode !== AutoSelectModes.MANUAL) { return; }
    const saved = settings.manualBackupProfileId === profile ? settings.manualBackupNode : '';
    const active = this.orchestrator.getCurrentConnectionTarget()?.nodeName ?? '';
    const primary = this.canRestorePrimary ? settings.manualBackupPrimary : active;
    const eligible = this.isConnected && this.orchestrator.appliedProfile() === profile
      && this.orchestrator.activeProxyChainKey().length === 0 && this.proxyMode !== 'direct' && primary.length > 0;
    if (!eligible && saved.length === 0) {
      promptAction.showToast({ message: '先连接手动选择的主节点，再设置备用节点' });
      return;
    }
    let choices: string[] = [];
    if (eligible) {
      if (this.backupDialogLoading) { return; }
      this.backupDialogLoading = true;
      const target = this.orchestrator.getCurrentConnectionTarget();
      const revision = ProfileRepository.revisionOf(profile);
      const current = (): boolean => this.pageMounted && !this.pendingStop && this.isConnected
        && profile === ProfileRepository.currentId() && profile === this.orchestrator.appliedProfile()
        && revision === ProfileRepository.revisionOf(profile) && target !== null
        && this.orchestrator.getCurrentConnectionTarget()?.generation === target.generation
        && this.orchestrator.getCurrentConnectionTarget()?.nodeName === active;
      try {
        const snapshot = await SettingsService.loadSnapshot();
        const api = await this.orchestrator.activeTunnelLatencyApi(snapshot);
        if (!current()) { return; }
        if (api !== null) { await CoreCatalogService.refresh(api, true, profile, current); }
        if (!current()) { return; }
        choices = ManualBackupPolicy.candidates(this.subs.nodesOf(profile), profile, primary, this.subs.listHiddenKeys())
          .map((node: ProxyNode): string => node.name);
      } catch (_error) {
        if (!this.pageMounted) { return; }
        promptAction.showToast({ message: '读取订阅节点失败，请重试' });
        return;
      } finally {
        this.backupDialogLoading = false;
      }
    }
    this.backupDialog = new CustomDialogController({
      builder: ManualBackupDialog({ primary: primary || settings.manualBackupPrimary, choices: choices, saved: saved,
        onSave: (name: string): void => { this.saveBackupPair(profile, primary, name); } })
    });
    this.backupDialog.open();
  }

  private async saveBackupPair(profile: string, primary: string, backup: string): Promise<void> {
    if (!this.pageMounted || profile !== ProfileRepository.currentId() || this.backupBusy) { return; }
    const active = this.orchestrator.getCurrentConnectionTarget()?.nodeName ?? '';
    if (backup.length > 0 && (!this.isConnected || this.pendingStop || this.orchestrator.appliedProfile() !== profile
      || (active !== primary && !this.canRestorePrimary)
      || !ManualBackupPolicy.candidates(this.subs.nodesOf(profile), profile, primary, this.subs.listHiddenKeys())
        .some((node: ProxyNode): boolean => node.name === backup))) {
      promptAction.showToast({ message: '当前线路已变化，请重新设置主备节点' });
      return;
    }
    try {
      await SettingsService.patchSettings((settings: AppSettings): void => {
        if (profile !== ProfileRepository.currentId() || settings.autoSelectMode !== AutoSelectModes.MANUAL) {
          throw new Error('Selection changed');
        }
        settings.manualBackupProfileId = backup.length > 0 ? profile : '';
        settings.manualBackupPrimary = backup.length > 0 ? primary : '';
        settings.manualBackupNode = backup;
      });
      this.backupAttemptAt = 0;
      this.syncBackupMonitor();
      if (backup.length > 0) { this.recheckExit('manual-backup-configured'); }
    } catch (_error) {
      promptAction.showToast({ message: '主备设置未保存，请重试' });
    }
  }

  private async tryBackup(restorePrimary: boolean): Promise<void> {
    if (this.backupBusy || !this.pageMounted || this.pendingStop || !this.isConnected) { return; }
    const settings = SettingsService.peek();
    if (settings === null) { return; }
    const active = this.orchestrator.getCurrentConnectionTarget()?.nodeName ?? '';
    if (restorePrimary ? !this.canRestorePrimary : !ManualBackupPolicy.configured(settings,
      ProfileRepository.currentId(), active)) { return; }
    if (!restorePrimary && Date.now() - this.backupAttemptAt < BACKUP_MONITOR_INTERVAL_MS) { return; }
    this.backupAttemptAt = Date.now();
    this.backupBusy = true;
    const isCurrent = (): boolean => this.pageMounted && !this.pendingStop
      && (restorePrimary || this.exitProbeFailures >= EXIT_WARNING_FAILURES
        || this.orchestrator.getCurrentConnectionTarget()?.nodeName === settings.manualBackupNode);
    try {
      if (await ManualBackupRecovery.switchNode(this.orchestrator, this.subs, settings, restorePrimary, isCurrent)) {
        this.backupSwitchedAutomatically = !restorePrimary;
        ConnectionTimeline.record(restorePrimary ? 'primary-restored' : 'backup-active');
        this.refreshDisplayNode();
        if (this.pageMounted && this.isConnected && !this.pendingStop) { this.recheckExit('manual-backup-switched'); }
      } else if (restorePrimary) {
        promptAction.showToast({ message: '暂未确认主节点可用，保持当前线路' });
      }
    } catch (_error) {
      ConnectionTimeline.record('backup-switch-failed');
      promptAction.showToast({ message: '主备切换未完成，请检查当前线路' });
    } finally {
      this.backupBusy = false;
    }
  }

  private showConnectionTimeline(): void {
    this.timelineDialog = new CustomDialogController({
      builder: ConnectionTimelineDialog({ state: String(this.orchestrator.state) })
    });
    this.timelineDialog.open();
  }

  private noteExitFailure(): void {
    this.exitProbeFailures++;
    if (this.exitProbeFailures >= EXIT_WARNING_FAILURES && !this.exitWarningRecorded) {
      this.exitWarningRecorded = true;
      ConnectionTimeline.record('exit-failed');
    }
  }

  private connectionOverview(): string {
    if (this.connectionIssue.length > 0) { return '连接异常 · ' + this.connectionIssue; }
    if (this.exitProbeFailures >= EXIT_WARNING_FAILURES) { return 'VPN 已建立 · 出口验证连续失败'; }
    if (this.publicIpRefreshing) { return 'VPN 已建立 · 正在验证出口…'; }
    return this.exitProbeFailures === 0 && this.exitVerifiedAt > 0
      ? 'VPN 已建立 · 出口已验证' : 'VPN 已建立 · 出口待验证';
  }

  private refreshDiagnostics(): void {
    this.orchestrator.diagnostics().then((d: AppDiagnostics) => {
      this.diagData = d;
    }).catch(() => {
      this.diagData = null;
    });
  }

  /**
   * 查询并刷新首页公网 IP。
   *
   * ## 2026-10-19 稳定性加固（0.4.0「取不到公网 IP」的直接修复）
   *
   * 旧实现的三个缺陷，任何一个都会让 UI 停在「获取失败」且不自愈：
   *   ① **没有请求代次**：两个并发调用各自 `await` 后无条件写 `publicIp`/
   *      `publicIpError`。启动期那次「直连」查询（此时还没隧道，弱网下最长 5s+8s）
   *      晚于连接后那次「走隧道」的成功查询返回时，会把已经显示的正确 IP
   *      **清空成红字**。0.3.3 因为连接慢、两次查询不重叠所以没暴露；0.4.0 把连接
   *      提速 0.3–1.5s 后必然重叠 → 这就是"部分用户、0.4 才有"的根因。
   *   ② **失败就清空**：`this.publicIp = ''` 让一次瞬时失败抹掉上一次的可用结果。
   *   ③ **`publicIpRefreshing` 可能永久为 true**：`PublicIpService.query()` 若在
   *      建连阶段同步抛异常（旧实现 `http.createHttp()` 在 try 之外），标志位再也
   *      复位不了，IP 区一直转圈。
   *
   * 现在的语义：
   *   · 每次调用取一个**递增代次**；只有「自己仍是最新一次调用」时才允许写 UI，
   *     过期结果直接丢弃（不覆盖新结果、不重置刷新标志）；
   *   · 失败时**保留上一次成功的 IP**（只在从未成功过时才显示错误文案），
   *     并在错误文案里区分「还没连上/查询失败」，避免误导；
   *   · `try/finally` 保证刷新标志一定复位；
   *   · 所有触发点都带 trigger 名字，日志可定位是谁发起的。
   *
   * @param trigger 触发来源，仅用于日志
   * @param clearBefore true 时先清空旧值（用户主动换节点/断开后重查的场景）
   */
  private async refreshPublicIp(trigger: string = 'manual', clearBefore: boolean = false): Promise<void> {
    const seq = ++this.ipQuerySeq;
    if (clearBefore) {
      this.publicIp = '';
      this.exitVerifiedAt = 0;
      this.exitProbeFailures = 0;
      this.connectionIssue = '';
    }
    const state = this.orchestrator.state;
    if (state !== ConnState.CONNECTED && state !== ConnState.DISCONNECTED && state !== ConnState.ERROR) {
      this.publicIpRefreshing = false;
      this.publicIpError = '';
      return; // 拆建/恢复中不查询本机直连出口，CONNECTED 事件负责补查。
    }
    this.publicIpRefreshing = true;
    this.publicIpError = '';
    try {
      const current = (): boolean => this.pageMounted && seq === this.ipQuerySeq && this.orchestrator.state === state;
      if (state === ConnState.CONNECTED && !await this.orchestrator.ensureExitQueryRoute()) {
        if (current() && this.publicIp.length === 0) { this.publicIpError = '出口查询通道暂未就绪'; }
        if (current()) { this.noteExitFailure(); }
        return;
      }
      if (!current()) { return; }
      const info: PublicIpInfo = await PublicIpService.query(trigger, state === ConnState.CONNECTED, current);
      if (seq !== this.ipQuerySeq) {
        // 已有更新的一次查询在跑：本结果作废，绝不覆盖（这就是旧版的核心 bug）
        return;
      }
      if (!this.pageMounted || this.orchestrator.state !== state) { return; }
      if (info.ip.length > 0) {
        this.publicIp = info.ip;
        this.exitProbeFailures = 0;
        if (state === ConnState.CONNECTED && this.exitWarningRecorded) {
          ConnectionTimeline.record('exit-recovered');
          this.exitWarningRecorded = false;
        }
        this.exitVerifiedAt = state === ConnState.CONNECTED ? Date.now() : 0;
        this.publicIpError = '';
      } else {
        if (state === ConnState.CONNECTED) { this.noteExitFailure(); }
        // 保留上一次成功的值；只有从来没有成功过才显示失败文案。
        if (this.publicIp.length === 0) {
          // 已连接却连「主端点 + 备用端点」都拿不到 IP —— 这不是显示问题，
          // 而是**隧道可能没有可用出口**（节点失效 / 选点没生效 / DNS 被污染）。
          // 文案要指向可行动的操作（换节点/重试），而不是让用户以为只是"没显示出来"。
          // 注意：ip-api 被限流时也可能走到这里，所以措辞用「可能」而非断言。
          this.publicIpError = this.isConnected
            ? '出口 IP 暂未查到'
            : '未连接，点击重试';
        }
      }
    } catch (e) {
      if (this.pageMounted && seq === this.ipQuerySeq && this.orchestrator.state === state) {
        AppLogger.warn('HomePage', `refreshPublicIp(${trigger}) threw: ${AppLogger.errText(e)}`);
        if (state === ConnState.CONNECTED) { this.noteExitFailure(); }
        if (this.publicIp.length === 0) {
          this.publicIpError = this.isConnected
            ? '出口 IP 暂未查到'
            : '未连接，点击重试';
        }
      }
    } finally {
      if (seq === this.ipQuerySeq) {
        this.publicIpRefreshing = false;
        if (this.exitProbeFailures >= EXIT_WARNING_FAILURES) { this.tryBackup(false); }
      }
    }
  }

  /**
   * 作废所有在飞的 IP 查询（连接状态切换时调用）。
   *
   * 为什么需要：连接成功后，启动期那次「直连出口」的查询结果已经**没有意义**
   * （它测的是本机宽带出口，不是代理出口）。只靠代次丢弃也能避免覆盖，但让它在
   * 隧道建好后继续占用连接/带宽、还可能撞上 ip-api 的按出口限流，得不偿失。
   * 递增代次后，那次调用的结果会被 `refreshPublicIp` 直接丢弃。
   */
  private invalidatePublicIpQueries(): void {
    this.ipQuerySeq = this.ipQuerySeq + 1;
    this.publicIpRefreshing = false;
    this.exitProbeFailures = 0;
  }

  private async toggleConnection(): Promise<void> {
    // 显式用户操作（电源按钮/卡片 toggle）：清除长时任务抑制态
    UiGuardian.clearExternalCancelSuppression();
    if (this.pendingStop || this.orchestrator.state === ConnState.DISCONNECTING) { return; }
    if (this.isConnected || this.isConnecting || this.pendingStart || this.startFeedback
      || this.pendingConnectAfterNodes || this.orchestrator.isRestarting()
      || (this.orchestrator.state === ConnState.ERROR && this.orchestrator.hasUnconfirmedStop())) {
      await this.stopConnectionFromUser();
      return;
    }
    await this.startConnectionIfNeeded();
  }

  private async stopConnectionFromUser(): Promise<void> {
    const request: number = ++this.startRequestSeq;
    this.pendingConnectAfterNodes = false;
    this.pendingStart = false;
    this.startFeedback = false;
    this.pendingStop = true;
    this.syncMiniConnectionState();
    this.stopNodeReadinessWatch();
    this.invalidatePublicIpQueries();
    this.publicIp = '';
    this.exitVerifiedAt = 0;
    this.connectionIssue = '';
    this.publicIpError = '';
    this.stopPublicIpRecover();
    const context = getContext(this) as Context;
    const nodeName: string = this.currentNodeName;
    // 立即撤销编排器事务/自愈意图，不能等节点查询或卡片写盘才发断开。
    const stopTask: Promise<void> = this.orchestrator.disconnect();
    FormStateSync.publish(context, FormStateSync.disconnecting(nodeName)).catch((): void => {});
    try {
      await stopTask;
      if (request !== this.startRequestSeq) { return; }
      await UiGuardian.releaseVpnTasks(context, async (): Promise<boolean> => {
        const authority = await this.orchestrator.authorityState();
        return request === this.startRequestSeq && !authority.desiredConnected;
      });
      await FormStateSync.reconcile(context);
    } catch (e) {
      if (request !== this.startRequestSeq) { return; }
      this.errorMessage = `断开失败：${AppLogger.errText(e)}`;
      promptAction.showToast({ message: this.errorMessage });
    } finally {
      if (request === this.startRequestSeq) {
        this.pendingStop = false;
        this.syncMiniConnectionState();
      }
    }
  }

  private async applyProxyMode(mode: string): Promise<void> {
    if (mode === this.proxyMode) { return; }
    const request = ++this.proxyModeRequest;
    this.proxyMode = mode;
    this.settings.proxyMode = mode;
    const label = mode === 'global' ? '全局模式' : (mode === 'direct' ? '直连模式（不保存）' : '规则模式');
    try {
      // 直连只用于本次会话；由编排器把临时模式带进重启配置，不写入磁盘。
      if (mode !== 'direct') {
        await SettingsService.patchSettings((s: AppSettings): void => { s.proxyMode = mode; });
      }
      if (request !== this.proxyModeRequest) { return; }
      const outcome = await this.orchestrator.applyProxyMode(mode);
      if (request !== this.proxyModeRequest) { return; }
      promptAction.showToast({ message: outcome === ProxyModeApply.RESTARTED
        ? `已切换${label}，代理已重启` : `已选择${label}` });
      if (outcome === ProxyModeApply.RESTARTED) {
        this.invalidatePublicIpQueries();
        this.refreshPublicIp('after-mode-change', true);
      }
    } catch (e) {
      if (request !== this.proxyModeRequest) { return; }
      AppLogger.warn(TAG, `apply proxy mode failed: ${AppLogger.errText(e)}`);
      this.proxyMode = this.orchestrator.currentProxyMode((await SettingsService.load()).proxyMode);
      promptAction.showToast({ message: `切换${label}失败，请重试` });
    }
  }

  @Builder
  ProxyModeButton(mode: string, label: string) {
    Button(this.proxyMode === mode ? '✓ ' + label : label, { type: ButtonType.Normal })
      .layoutWeight(1)
      .constraintSize({ minHeight: 44 })
      .padding({ left: 4, right: 4 })
      .fontSize(14)
      .fontWeight(this.proxyMode === mode ? FontWeight.Bold : FontWeight.Medium)
      .fontColor(this.proxyMode === mode ? TunBoxColors.textOnPrimaryFor(this.themeRevision)
        : TunBoxTextColors.secondaryFor(this.themeRevision))
      .backgroundColor(this.proxyMode === mode ? TunBoxColors.primaryFor(this.themeRevision) : Color.Transparent)
      .borderRadius(7)
      .accessibilityText(this.proxyMode === mode ? label + '，已选中' : label)
      .animation(TunBoxMotion.stateChange())
      .onClick(() => this.applyProxyMode(mode))
  }

  /** 关闭诊断面板（蒙层点击与面板内「关闭」共用；离场动画由 build 里的 transition 负责） */
  private closeDiagnostics(): void {
    this.showDiagnostics = false;
  }

  private connectionStatusText(): string {
    if (this.pendingStop || this.isStopping) { return '正在断开'; }
    if (this.isRecovering) {
      const recovery = this.orchestrator.reconnectState();
      if (recovery.networkType === 'none') { return '等待网络恢复'; }
      if (recovery.active && recovery.pendingDelayMs > 0) {
        return `等待第 ${recovery.attempts}/${recovery.maxAttempts} 次重试`;
      }
      return '正在恢复 VPN 连接';
    }
    if (this.isConnecting || this.startFeedback) { return '正在连接'; }
    if (this.errorMessage.includes('已停止重试') || this.errorMessage.includes('最大尝试次数')) {
      return '自动恢复已停止';
    }
    if (this.errorMessage.length > 0) { return this.isConnected ? '断开失败' : '连接失败'; }
    return this.isConnected ? 'VPN 已建立' : '未连接';
  }

  @Builder
  UpdateNotice() {
    Row({ space: 8 }) {
      Button(`发现新版本 v${this.updateVersion}`, { type: ButtonType.Normal })
        .layoutWeight(1)
        .constraintSize({ minHeight: 44 })
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(TunBoxColors.primaryFor(this.themeRevision))
        .backgroundColor(Color.Transparent)
        .onClick(() => { this.onOpenUpdate(); })
      Button('稍后', { type: ButtonType.Normal })
        .constraintSize({ minHeight: 44 })
        .padding({ left: 12, right: 12 })
        .fontSize(12)
        .fontColor(TunBoxColors.textSecondaryFor(this.themeRevision))
        .backgroundColor(Color.Transparent)
        .accessibilityText('关闭本次更新提示')
        .onClick(() => { this.onDismissUpdate(); })
    }
    .width('100%')
    .borderRadius(TunBoxGeometry.cardRadiusSmall)
    .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
    .border({ width: 1, color: TunBoxColors.cardBorder(this.themeRevision) })
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      // 底层背景列（文档骨架：纯色画布，不再用渐变/玻璃底）；
      // expandSafeArea 仅作用于背景，内容仍布局在安全区内（顶栏不被状态栏遮挡）。
      Column().width('100%').height('100%')
        .linearGradient({ angle: 180, colors: [[TunBoxColors.bgGradientStart(this.themeRevision), 0.0], [TunBoxColors.bgGradientEnd(this.themeRevision), 1.0]] })
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])

      Column() {
        Scroll() {
          Column({ space: 12 }) {
            if (this.routeLogMinutes > 0) {
              Row({ space: 8 }) {
                Text((this.isConnected ? '日志记录中' : '日志等待 VPN') + ' · 剩余 ' + this.routeLogMinutes + ' 分钟')
                  .fontSize(12).layoutWeight(1).fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
                  .onClick((): void => { router.pushUrl({ url: 'pages/RouteLogsPage' }); })
                Button('停止').height(28).fontSize(12)
                  .onClick((): void => { RouteLogCapture.instance().stop(); })
              }.width('100%').padding({ left: 12, right: 8, top: 4, bottom: 4 })
                .borderRadius(TunBoxGeometry.cardRadiusSmall)
                .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
            }
            Column({ space: 8 }) {
              CelestialPowerOrb({
                isConnected: this.isConnected,
                isConnecting: this.pendingStop || (!this.isConnected && (this.isConnecting || this.startFeedback)),
                isStopping: this.pendingStop || this.isStopping,
                ipText: '',
                onToggle: (): void => {
                  this.toggleConnection();
                }
              })
              Text(this.routeSwitchStatus.length > 0 ? this.routeSwitchStatus
                : this.isConnected && !this.pendingStop && !this.isStopping ? this.connectionOverview() : this.connectionStatusText())
                .fontSize(15)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.isConnected && !this.pendingStop && this.routeSwitchStatus.length === 0
                  && this.exitProbeFailures >= EXIT_WARNING_FAILURES ? TunBoxColors.danger
                  : TunBoxTextColors.primaryFor(this.themeRevision))
              if (this.isConnected && this.routeSwitchStatus.length === 0 && !this.pendingStop && !this.isStopping) {
                Text('点击拨盘断开').fontSize(12).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
				if (this.publicIp.length > 0) { Text((this.exitProbeFailures > 0 ? '上次出口 IP：' : '出口 IP：') + this.publicIp).width('100%').textAlign(TextAlign.Center).fontSize(13).fontColor(TunBoxTextColors.primaryFor(this.themeRevision)).maxLines(2) }
				if (this.publicIp.length > 0 && this.exitVerifiedAt > 0) { Text('最近验证：' + new Date(this.exitVerifiedAt).toLocaleString()).fontSize(12).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision)) }
                if (this.connectionIssue.length > 0) {
                  Button(this.repairingConnection ? '正在恢复…' : '重建 VPN 连接').height(36).fontSize(12)
                    .enabled(!this.repairingConnection)
                    .onClick((): void => { this.repairConnection(); })
                } else if (this.exitProbeFailures > 0 || (!this.publicIpRefreshing && this.publicIp.length === 0)) {
                  Row({ space: 8 }) {
                    Button('重试当前节点').height(36).fontSize(12)
                      .enabled(!this.publicIpRefreshing)
                      .onClick((): void => { this.recheckExit('home-exit-ip-retry'); })
                    if (this.exitProbeFailures >= EXIT_WARNING_FAILURES) {
                      Button('更换节点').height(36).fontSize(12)
                        .onClick((): void => { this.onOpenNodes(); })
                    }
                  }
                }
              }
              if (this.pageReady && !this.isConnected && !this.isConnecting
                && !this.startFeedback && !this.hasUsableNodes()) {
                Row({ space: 8 }) {
                  Button('导入订阅').height(40).fontSize(13)
                    .onClick((): void => { this.addSubscriptionRequest++; })
                  Button('从文件恢复').height(40).fontSize(13)
                    .onClick((): void => { router.pushUrl({ url: 'pages/BackupPage' }); })
                }
              }
              if (this.startHint.length > 0) {
                Text(this.startHint)
                  .width('100%')
                  .fontSize(12)
                  .fontColor(TunBoxColors.textMutedFor(this.themeRevision))
                  .textAlign(TextAlign.Center)
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .transition(TunBoxMotion.revealDown())
              }
              if (this.errorMessage.length > 0 && !this.pendingStop && !this.isConnecting && !this.startFeedback) {
                Text(this.errorMessage)
                  .width('100%')
                  .fontSize(12)
                  .fontColor(TunBoxColors.danger)
                  .textAlign(TextAlign.Center)
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Row({ space: 8 }) {
                  Button(this.failureAction(), { type: ButtonType.Normal })
                    .fontSize(13)
                    .height(36)
                    .backgroundColor(TunBoxColors.primaryFor(this.themeRevision))
                    .onClick(() => { this.runFailureAction(); })
                }
              }
              Row({ space: 8 }) {
                Button('连接自检', { type: ButtonType.Normal })
                  .fontSize(13).height(40).fontColor(TunBoxTextColors.accentBlueFor(this.themeRevision))
                  .backgroundColor(Color.Transparent)
                  .onClick((): void => { this.inspectConnection(); })
                Button('故障时间线', { type: ButtonType.Normal })
                  .fontSize(13).height(40).fontColor(TunBoxTextColors.accentBlueFor(this.themeRevision))
                  .backgroundColor(Color.Transparent)
                  .onClick((): void => { this.showConnectionTimeline(); })
              }
              if (this.autoSelectMode === AutoSelectModes.MANUAL) {
                Row({ space: 8 }) {
                  Button(this.backupLabel.length > 0 ? '主备设置' : '设置备用节点')
                    .fontSize(12).height(36).enabled(!this.backupBusy)
                    .onClick((): void => { this.chooseBackup(); })
                  if (this.canRestorePrimary) {
                    Button(this.backupBusy ? '验证主节点…' : '切回主节点').fontSize(12).height(36)
                      .enabled(!this.backupBusy).onClick((): void => { this.tryBackup(true); })
                  }
                }
                if (this.backupLabel.length > 0) {
                  Text(this.backupLabel).fontSize(12).width('100%').textAlign(TextAlign.Center)
                    .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
                }
              }
              Divider().color(TunBoxColors.cardBorder(this.themeRevision)).width('100%')
              Row({ space: 8 }) {
                Text(this.isConnected
                  ? (this.activeProxyChainEntry.length > 0 ? '链式出口' : '当前线路') : '当前节点')
                  .fontSize(13).fontWeight(FontWeight.Medium)
                  .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision)).layoutWeight(1)
                Row({ space: 3 }) {
				  Text('选点方式').fontSize(12).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
                  this.SelectionModeButton(AutoSelectModes.AUTO, '自动')
                  this.SelectionModeButton(AutoSelectModes.MANUAL, '手动')
                }
                .padding(2)
                .borderRadius(8)
                .border({ width: 1, color: TunBoxColors.cardBorder(this.themeRevision) })
              }.width('100%')
              Button({ type: ButtonType.Normal }) {
                Row({ space: 8 }) {
                  Text(this.selectionModeBusy ? '正在切换节点模式…'
                    : this.nodesLoading ? '加载中…'
                    : this.isConnected && this.connectedExit.length > 0 ? this.connectedExit
                    : this.currentNodeName.length > 0 ? this.currentNodeName : '选择节点')
                    .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                    .fontSize(17).fontWeight(FontWeight.Bold).fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
                  Text(this.autoSelectMode === AutoSelectModes.AUTO ? '查看节点' : '更换节点')
                    .fontSize(12).fontColor(TunBoxTextColors.accentBlueFor(this.themeRevision))
                  Image($r('app.media.ic_arrow_right')).width(13).height(13)
                    .fillColor(TunBoxColors.textMutedFor(this.themeRevision))
                }.width('100%')
              }
              .width('100%').constraintSize({ minHeight: 44 }).padding(0)
              .backgroundColor(Color.Transparent)
              .accessibilityText(`当前节点 ${this.currentNodeName}，打开节点页`)
              .onClick((): void => { this.onOpenNodes(); })
              if (this.selectionContext.length > 0) {
                Text(this.selectionContext).fontSize(12).width('100%').maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
              }
              if (this.isConnected && this.activeProxyChainEntry.length > 0) {
                Text('经 ' + this.activeProxyChainEntry).fontSize(12).width('100%')
                  .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
                  .accessibilityDescription('入口节点到出口节点')
              }
              Divider().color(TunBoxColors.cardBorder(this.themeRevision)).width('100%')
			  Text('路由模式').width('100%').fontSize(13).fontWeight(FontWeight.Medium).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
              Row({ space: 2 }) {
                this.ProxyModeButton('rule', '规则')
                this.ProxyModeButton('global', '全局')
                this.ProxyModeButton('direct', '直连')
              }
              .width('100%').padding(2)
              .borderRadius(9)
              .border({ width: 1, color: TunBoxColors.cardBorder(this.themeRevision) })
            }
            .width('100%').padding({ left: 14, right: 14, top: 8, bottom: 14 })
            .alignItems(HorizontalAlign.Center)
            .borderRadius(TunBoxGeometry.cardRadiusSmall)
            .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
            .border({ width: 1, color: TunBoxColors.cardBorder(this.themeRevision) })

            // ── 订阅区块（2026-10-28：订阅从独立页签迁到主页，对齐 ClashPlus「内联 profiles」）──
            // 点订阅卡 → 全屏覆盖展开节点列表（bindContentCover），选完节点自动返回。
            if (this.updateVersion.length > 0) {
              this.UpdateNotice()
            }

            SubscriptionSection({ addRequest: this.addSubscriptionRequest, refreshRequest: this.refreshSubscriptionRequest })
              .width('100%')



          }
          .width('100%')
          // 页签页底部为悬浮 Dock 留白（TunBoxGeometry.dockClearance = 96，契约硬性规则）
          .padding({
            left: TunBoxGeometry.pagePadding,
            right: TunBoxGeometry.pagePadding,
            // 顶栏是浮层（见 build() 末尾）：首屏内容要让出它的总高，
            // 滚动起来以后内容从玻璃底下穿过 —— 2026-10-30 用户要求「渐变模糊」。
            top: TunBoxGeometry.headerReserve(),
            bottom: TunBoxGeometry.dockClearance()
          })
        }.edgeEffect(EdgeEffect.Spring)
        .fadingEdge(true, { fadingEdgeLength: LengthMetrics.vp(TunBoxGeometry.scrollFadeEdge) })
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
      }
      .width('100%')
      .height('100%')

      // ── 1. 顶部导航浮层（文档 §2.1，无返回）：半透明玻璃 + 下缘渐隐，
      //      内容从它下面滚过去时是「渐变模糊」而不是硬切一块。rightSlot 只留主题切换 ──
      TopNavBar({ title: 'TunboxSub', titleSize: 27 }) {
        Row({ space: 8 }) {
          Button({ type: ButtonType.Normal }) {
            SymbolGlyph(this.isDarkTheme(this.themeRevision) ? $r('sys.symbol.sun_max') : $r('sys.symbol.moon'))
              .fontSize(20)
              .fontColor([TunBoxColors.primaryFor(this.themeRevision)])
          }
          .width(44)
          .height(40)
          .padding(0)
          .borderRadius(9)
          .border({ width: 1, color: TunBoxColors.cardBorder(this.themeRevision) })
          .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
          .clickEffect(TunBoxMotion.pressControl())
          .accessibilityText(this.isDarkTheme(this.themeRevision) ? '切换到浅色模式' : '切换到深色模式')
          .onClick(() => this.toggleTheme())
        }
        .alignItems(VerticalAlign.Center)
      }

      // 诊断面板：蒙层淡入淡出、面板从底边升起（离场原路返回）。
      // 蒙层只负责画颜色；点击语义与改造前完全一致 —— 仍由下面这个全屏容器接管
      // （面板以外的空白处点一下关闭），只是两者现在各有自己的转场。
      if (this.showDiagnostics) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(TunBoxColors.scrim)
          .transition(TunBoxMotion.fade())
        Column() {
          Blank()
          DiagnosticsSheet({
            diag: this.diagData,
            onRefresh: () => {
              this.refreshDiagnostics();
            },
            onClose: () => { this.closeDiagnostics(); }
          })
            .height('78%')
        }
        .width('100%')
        .height('100%')
        .transition(TunBoxMotion.sheetRise())
        .onClick(() => { this.closeDiagnostics(); })
      }
    }
    .width('100%')
    .height('100%')
  }
}

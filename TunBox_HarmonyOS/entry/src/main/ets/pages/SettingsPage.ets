/**
 * 设置中心（2026-10-18 UI 精简：隐藏网络重连 / 故障切换 / 诊断三项高级选项）
 *
 * 职责：把第二阶段新增的设置项以分组形式呈现，读写均走既有服务：
 *   - 读取：SettingsService.load() → AppSettings（页面首次进入取持久化真实值）
 *   - 写入：SettingsService.patchSettings(mutator)（字段级写入：mutator 拿到刚从盘上读出的
 *     最新设置，只改本页拥有的字段；内部 fromJson(toJson()) 归一化，与 UI 夹取形成双重夹取）。
 *     ⚠ 不要再用 load() → 改字段 → save(整份)：两个写者各持一份内存副本时后写者会把
 *     先写者的字段整片盖回旧值（审计 F2，2026-10-27 全量迁移完毕）。
 * 每项改动即时落盘并 showToast 反馈；返回主页后再次进入仍读回真实值（不丢状态）。
 *
 * 约束：本文件只调用既有服务的公开接口，不修改 Orchestrator/AppSettings/SettingsService。
 * 2026-10-17 用户要求：设置页不再暴露「重连退避上限」三档时间 —— 编排器固定用
 * 内置最优默认 8s（RECONNECT_MAX_MS），用户只需控制「自动重连」开关。
 *
 * 2026-10-18 用户要求：简化设置，不要让用户选择复杂的配置项
 * - 网络重连 → 默认开启，完全隐藏
 * - 故障切换 → 默认开启，完全隐藏（3 次失败即切换、60 秒冷却为最优值）
 * - 诊断自检 → 默认开启，完全隐藏（自动修复、最多 2 步）
 * 用户感知：无感保障连接质量，无需任何配置。
 */
import { router, promptAction, LengthMetrics } from '@kit.ArkUI';
import { RulesEditorSnapshot, RulesPageParams } from '../commons/models/RulesEditorSnapshot';
import { TabLifecycleBridge } from '../commons/utils/TabLifecycleBridge';
import { TunBoxColors, TunBoxGeometry } from '../theme/TunBoxTokens';
import { TunBoxTextColors } from '../theme/TextColors';
import { ThemeService, AppThemeMode } from '../theme/ThemeService';
import { TopNavBar } from '../components/TopNavBar';
import { LauncherIconPicker } from '../components/LauncherIconPicker';
import { AppInfo } from '../commons/utils/AppInfo';
import { SettingsService } from '../commons/services/SettingsService';
import { AppSettings, AutoSelectModes } from '../commons/models/AppSettings';
import { ConnectionOrchestrator, ConnState } from '../commons/services/ConnectionOrchestrator';
import { SubscriptionService } from '../commons/services/SubscriptionService';
import { GeoAssetStatus } from '../commons/services/ConnectionOrchestrator';
import { LocalSubConverter } from '../commons/services/LocalSubConverter';
// 订阅转换：URL 拉取 + 与订阅解析同一条转换实现（SubConverter = mihomo ConvertsV2Ray 移植）
import { SubscriptionFetchPolicy } from '../commons/services/SubscriptionFetchPolicy';
import { SubConverter } from '../commons/tunbox/SubConverter';
import { ProfileConfigMerger } from '../commons/tunbox/ProfileConfigMerger';
import { AppLogger } from '../commons/utils/AppLogger';
import { DiagnosticExportService } from '../commons/services/DiagnosticExportService';
import { DiagnosticDateRange } from '../commons/services/DiagnosticDateRange';
import { DiagnosticExportDialog } from '../components/DiagnosticExportDialog';
import { UpdateChecker } from '../commons/services/UpdateChecker';
import { UpdateDialog } from '../components/UpdateDialog';

/**
 * 2026-10-17 用户要求：重连退避上限不再暴露三档时间选项 —— 固定为 8s
 * （与 Orchestrator 的 RECONNECT_MAX_MS 一致的最优默认值），用户只需
 * 开/关「自动重连」。退避上限的进程内记忆与设置 UI 一并移除。
 */
/** 内容列最大宽度（与原 UiTokens.pageMaxWidth 取值一致，平板/折叠屏防过宽） */

function formatGeoSize(bytes: number): string {
  if (bytes <= 0) {
    return '-';
  }
  if (bytes < 1024 * 1024) {
    return `${(bytes / 1024).toFixed(0)} KB`;
  }
  return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
}

@Component
export struct SettingsView {
  @StorageLink('theme_revision') themeRevision: number = 0;
  /** 宿主（底部页签 MainPage / 路由包装页 SettingsPage）「重新展示」通知桥（替代 onPageShow 语义） */
  shownBridge?: TabLifecycleBridge;

  @State appRoutingSummary: string = '正在读取应用分流…';
  /** 广告拦截规则状态（原首页「规则模式」卡片迁入，语义与首页 rulesStatusText 一致） */
  @State adRulesSummary: string = '正在读取规则状态…';
  @State siteRoutingSummary: string = '正在读取网站分流…';
  // ── 选点 ──
  @State autoSelectMode: string = AutoSelectModes.MANUAL;
  @State currentNodeName: string = '';
  @State switchReason: string = '';
  @State switchFrom: string = '';
  @State switchTo: string = '';
  // ── 数据与规则（geo 资产） ──
  @State geoAssets: GeoAssetStatus[] = [];
  @State assetSource: string = 'auto';
  @State geoUpdatingId: string = '';
  // ── 网络（IPv6 双栈，产品默认开）──
  @State ipv6Enabled: boolean = true;
  /** DNS 覆写开关（默认开）：关闭时优先保留订阅中的 DNS 上游与策略 */
  @State dnsOverrideEnabled: boolean = true;
  /** FlClash 口径的测速超时（ms，默认 8000，白名单档 §5.7）。 */
  /**
   * 深浅色主题（2026-10-20 新增）：直接镜像 ThemeService 在 AppStorage 里的 theme_mode，
   * 因此主页太阳按钮改了它也会同步（StorageLink 双向）。
   * SYSTEM = 跟随系统（默认）；LIGHT / DARK = 用户固定。
   */
  @StorageLink('theme_mode') themeMode: AppThemeMode = AppThemeMode.SYSTEM;
  // ── 关于 ──
  @State collectingLogs: boolean = false;
  @State updateBusy: boolean = false;
  @State updateStatus: string = '';
  private updateViewActive: boolean = false;
  private updateDialog?: CustomDialogController;
  private diagnosticDialog?: CustomDialogController;
  @State floatingQuickLaunchEnabled: boolean = false;
  @StorageLink('reduce_motion') private reduceMotion: boolean = false;
  /** 顶栏标题（app.string.settings_title 的本地化取值；TopNavBar.title 为 string 型） */
  private settingsTitle: string = '';

  private settings: AppSettings = new AppSettings();
  private openingRules: boolean = false;
  private floatingQuickLaunchWriteSequence: number = 0;
  private persistedFloatingQuickLaunchEnabled: boolean = false;
  private orchestrator: ConnectionOrchestrator = ConnectionOrchestrator.instance();
  private subs: SubscriptionService = SubscriptionService.instance();

  aboutToAppear(): void {
    this.updateViewActive = true;
    // 顶栏标题：读取当前语言的本地化文案（与原 Text($r(...)) 呈现一致）
    try {
      this.settingsTitle = getContext(this).resourceManager.getStringSync($r('app.string.settings_title'));
    } catch (e) {
      this.settingsTitle = '设置';
    }
    if (this.shownBridge !== undefined) {
      this.shownBridge.setShowHandler((): void => { this.bootstrap(); });
    } else {
      this.bootstrap();
    }
  }

  aboutToDisappear(): void {
    this.updateViewActive = false;
    this.updateDialog?.close();
    this.diagnosticDialog?.close();
    if (this.shownBridge !== undefined) {
      this.shownBridge.setShowHandler(null);
    }
  }

  private async bootstrap(): Promise<void> {
    const ctx = getContext(this) as Context;
    this.orchestrator.init(ctx);
    try {
      await SettingsService.init(ctx);
      this.settings = await SettingsService.load();
      this.reduceMotion = this.settings.reduceMotion;
    } catch (error) {
      const message = '读取失败，重新进入设置可重试';
      this.appRoutingSummary = message;
      this.adRulesSummary = message;
      this.siteRoutingSummary = message;
      AppLogger.warn('SettingsPage', `read routing summaries failed: ${AppLogger.errText(error)}`);
      return;
    }
    this.floatingQuickLaunchEnabled = this.settings.floatingQuickLaunchEnabled;
    this.persistedFloatingQuickLaunchEnabled = this.settings.floatingQuickLaunchEnabled;
    AppStorage.setOrCreate('floating_quick_launch_enabled', this.settings.floatingQuickLaunchEnabled);
    this.refreshAppRoutingSummary();
    // 每次进入：从持久化读取真实值回填（缺字段/脏值由 AppSettings.fromJson 兜底）
    this.autoSelectMode = AutoSelectModes.normalize(this.settings.autoSelectMode);
    this.ipv6Enabled = this.settings.ipv6Enabled;
    this.dnsOverrideEnabled = this.settings.dnsOverrideEnabled !== false;
    this.updateNetworkDraft();
    this.assetSource = this.settings.assetSource;
    this.refreshGeoStatuses();
    try {
      await this.subs.init(ctx);
      this.refreshNodeAndSwitchInfo();
    } catch (error) {
      AppLogger.warn('SettingsPage', `read subscription status failed: ${AppLogger.errText(error)}`);
    }
  }

  private async setReduceMotion(enabled: boolean): Promise<void> {
    const previous = this.reduceMotion;
    this.reduceMotion = enabled;
    try {
      await SettingsService.patchSettings((settings: AppSettings): void => { settings.reduceMotion = enabled; });
      await SettingsService.flushNow();
    } catch (_error) {
      this.reduceMotion = previous;
      promptAction.showToast({ message: '动效设置未保存，请重试' });
    }
  }

  private async checkForUpdate(): Promise<void> {
    if (this.updateBusy) { return; }
    this.updateBusy = true;
    this.updateStatus = '正在检查 GitHub 版本…';
    try {
      const result = await UpdateChecker.check();
      this.updateStatus = result.message;
      if (this.updateViewActive && result.asset !== null) {
        this.updateDialog = new CustomDialogController({
          builder: UpdateDialog({ asset: result.asset }),
          autoCancel: false,
          customStyle: true,
          width: '88%'
        });
        this.updateDialog.open();
      }
    } catch (error) {
      this.updateStatus = '检查更新失败，请重试';
    } finally {
      this.updateBusy = false;
    }
  }

  private chooseDiagnosticRange(): void {
    if (this.collectingLogs) { return; }
    this.diagnosticDialog = new CustomDialogController({
      builder: DiagnosticExportDialog({
        onExport: (range: DiagnosticDateRange | null): void => { this.exportDiagnosticLogs(range); }
      })
    });
    this.diagnosticDialog.open();
  }

  private async exportDiagnosticLogs(range: DiagnosticDateRange | null): Promise<void> {
    if (this.collectingLogs) { return; }
    this.collectingLogs = true;
    try {
      const context = getContext(this) as Context;
      const count = await DiagnosticExportService.save(context, String(this.orchestrator.state), range);
      if (count < 0) { return; }
      if (range !== null && count === 0) {
        promptAction.showToast({ message: '所选日期没有保留的诊断记录' });
        return;
      }
      promptAction.showToast({ message: `已导出诊断日志（${count} 个来源），分享前请检查隐私` });
    } catch (e) {
      AppLogger.error('SettingsPage', `diagnostic export failed: ${AppLogger.errText(e)}`);
      promptAction.showToast({ message: '日志导出失败，请检查保存位置和剩余空间后重试' });
    } finally { this.collectingLogs = false; }
  }

  private async openRulesPage(): Promise<void> {
    if (this.openingRules) { return; }
    this.openingRules = true;
    try {
      await SettingsService.init(getContext(this) as Context);
      const settings = await SettingsService.load();
      const params = new RulesPageParams();
      params.initialRules = RulesEditorSnapshot.fromSettings(settings);
      await router.pushUrl({ url: 'pages/RulesPage', params: params });
    } catch (e) {
      promptAction.showToast({ message: '读取规则设置失败，请重试' });
    } finally {
      this.openingRules = false;
    }
  }

  /** 只展示当前模式对应的数量，切回本页时与保存结果同步。 */
  private refreshAppRoutingSummary(): void {
    let summary = '全部进 VPN';
    if (this.settings.appRoutingMode === 'exclude') {
      summary = `所选直连 · 已选 ${this.settings.excludedApps.length} 个`;
    } else if (this.settings.appRoutingMode === 'include') {
      summary = `所选进 VPN · 已选 ${this.settings.includedApps.length} 个`;
    }
    // 规则引擎与去广告是**两个独立开关**（2026-10-23 用户口径）：分开写，
    // 避免「去广告开、规则引擎关」被显示成「规则已关闭」。
    const engine = this.settings.rulesEnabled ? '规则引擎开' : '规则引擎关';
    const ad = this.settings.hyperAdRulesEnabled ? '去广告开' : '去广告关';
    this.adRulesSummary = `${engine} · ${ad}`;
    this.siteRoutingSummary = `代理 ${this.settings.forceProxySites.length} · 直连 ${this.settings.forceDirectSites.length}`;
    this.appRoutingSummary = this.settings.appRoutingNeedsReview
      ? summary + ' · 待确认，请进入检查' : summary;
  }

  private refreshNodeAndSwitchInfo(): void {
    // 作用域化：跨订阅旧偏好不再当「当前节点」显示；name+id 双锚防止只留 name 时丢选中。
    const node = this.subs.resolveUserPreference(
      this.settings.preferredNodeId, this.settings.preferredNodeName);
    if (node !== null) {
      this.currentNodeName = node.name;
    } else {
      this.currentNodeName = this.subs.nodes.length > 0 ? this.subs.nodes[0].name : '';
    }
    this.switchReason = this.orchestrator.autoSwitchReason();
    this.switchFrom = this.orchestrator.lastFailoverFromName();
    this.switchTo = this.orchestrator.lastFailoverToName();
  }


  // ── 网络（IPv6 双栈）─────────────────────────────────────────────

  /**
   * 把转换出来的本地订阅链接交给订阅页导入。
   *
   * 复用 `tunboxsub://import` 的同一条通道（`import_request_url` + `import_request_seq` + @Watch），
   * 不另写一套导入逻辑：格式判定、去重、明文 http 闸门、失败提示仍由订阅页那一条链路负责。
   */
  @State private networkApplying: boolean = false;
  @State private networkPending: number = 0;
  @State private networkApplyResult: string = '';
  private networkRetry: boolean = false;

  private updateNetworkDraft(): void {
    this.networkPending = Number(this.ipv6Enabled !== this.settings.ipv6Enabled)
      + Number(this.dnsOverrideEnabled !== (this.settings.dnsOverrideEnabled !== false));
  }

  private async applyNetworkSettings(): Promise<void> {
    if (this.networkApplying || (this.networkPending === 0 && !this.networkRetry)) { return; }
    this.networkApplying = true;
    this.networkApplyResult = '';
    const ipv6 = this.ipv6Enabled;
    const dns = this.dnsOverrideEnabled;
    try {
      const connected = (await this.orchestrator.authorityState()).connected
        || this.orchestrator.state === ConnState.CONNECTING || this.orchestrator.state === ConnState.RECONNECTING
        || this.orchestrator.state === ConnState.RECOVERING;
      const latest = await SettingsService.load();
      const changeIpv6 = ipv6 !== this.settings.ipv6Enabled;
      const changeDns = dns !== (this.settings.dnsOverrideEnabled !== false);
      const nextIpv6 = changeIpv6 ? ipv6 : latest.ipv6Enabled;
      const nextDns = changeDns ? dns : latest.dnsOverrideEnabled !== false;
      await SettingsService.patchSettings((settings: AppSettings): void => {
        if (changeIpv6) { settings.ipv6Enabled = nextIpv6; }
        if (changeDns) { settings.dnsOverrideEnabled = nextDns; }
      });
      await SettingsService.flushNow();
      this.settings.ipv6Enabled = nextIpv6;
      this.settings.dnsOverrideEnabled = nextDns;
      this.ipv6Enabled = nextIpv6;
      this.dnsOverrideEnabled = nextDns;
      this.updateNetworkDraft();
      this.networkRetry = connected;
      await this.applyNetworkConnection(connected);
    } catch (_error) {
      this.networkApplyResult = this.networkRetry ? '设置已保存，连接尚未恢复' : '保存失败，请重试';
    } finally {
      this.networkApplying = false;
    }
  }

  private async applyNetworkConnection(connected: boolean): Promise<void> {
    const restarted = connected && await this.orchestrator.restartIfConnected('network-settings');
    this.networkRetry = connected && !restarted;
    this.networkApplyResult = restarted ? '已应用，VPN 已恢复'
      : connected ? '设置已保存，连接尚未恢复' : '已保存，下次连接时生效';
  }

  private setFloatingQuickLaunchEnabled(v: boolean): void {    this.floatingQuickLaunchEnabled = v;
    AppStorage.setOrCreate('floating_quick_launch_enabled', v);
    const sequence = ++this.floatingQuickLaunchWriteSequence;
    SettingsService.patchSettings((s: AppSettings): void => {
      s.floatingQuickLaunchEnabled = v;
    }).then((): void => {
      this.persistedFloatingQuickLaunchEnabled = v;
    }).catch((): void => {
      if (sequence !== this.floatingQuickLaunchWriteSequence) {
        return;
      }
      this.floatingQuickLaunchEnabled = this.persistedFloatingQuickLaunchEnabled;
      AppStorage.setOrCreate('floating_quick_launch_enabled', this.persistedFloatingQuickLaunchEnabled);
      promptAction.showToast({ message: $r('app.string.settings_save_failed_toast') });
    });
  }


  /**
   * 深浅色主题：默认跟随系统（SYSTEM）。关掉「跟随系统」时固定为当前外观，
   * 之后由主页太阳按钮在浅色/深色之间切换（ThemeService.toggle）。
   * setMode 内部会 setColorMode + 刷新 AppStorage 的 theme_mode / theme_revision，
   * 全 App 立即重绘；不涉及隧道，所以不需要重连。
   */
  private setFollowSystemTheme(follow: boolean): void {
    const next: AppThemeMode = follow
      ? AppThemeMode.SYSTEM
      : (ThemeService.isDark() ? AppThemeMode.DARK : AppThemeMode.LIGHT);
    ThemeService.setMode(next).then((): void => {
      promptAction.showToast({
        message: follow ? '主题已跟随系统' : '已固定当前主题（主页太阳按钮可切换）'
      });
    }).catch((): void => {
      promptAction.showToast({ message: $r('app.string.settings_save_failed_toast') });
    });
  }

  // ── 数据与规则（geo 资产管理） ────────────────────────────────────

  private refreshGeoStatuses(): void {
    this.geoAssets = this.orchestrator.geoAssetStatuses();
  }

  /** Smart 选点模型状态文案（原「数据与规则」卡片里的 model 行，现并入「网络与数据」） */
  private smartModelStatusText(): string {
    for (let i = 0; i < this.geoAssets.length; i++) {
      if (this.geoAssets[i].id === 'model') {
        return this.geoStatusText(this.geoAssets[i]);
      }
    }
    return '未就绪（需要手动更新）';
  }

  private geoStatusText(asset: GeoAssetStatus): string {
    if (!asset.ready) {
      // 用户口径（2026-10-22）：Smart 选点模型不随连接后台补齐，必须用户手动更新；
      // GeoIP 仍会在连接成功后自动补齐。
      // （去广告规则集已随包内置，不再是本页的资产，见 2026-10-23 口径。）
      return asset.id === 'model' ? '未就绪（需要手动更新）' : '未就绪（连接后自动补齐）';
    }
    let age = '';
    if (asset.mtimeMs > 0) {
      const days = Math.floor((Date.now() - asset.mtimeMs) / 86400000);
      age = days <= 0 ? '今天更新' : `${days} 天前更新`;
    }
    return `就绪 · ${formatGeoSize(asset.sizeBytes)} · ${age}`;
  }





  private async updateAsset(id: string): Promise<void> {
    if (this.geoUpdatingId.length > 0) {
      return;
    }
    this.geoUpdatingId = id;
    try {
      const err = await this.orchestrator.refreshGeoAsset(id, this.assetSource);
      promptAction.showToast({ message: err.length > 0 ? err : '更新完成' });
    } catch (e) {
      promptAction.showToast({ message: id === 'model'
        ? '模型下载失败，请先使用普通节点启动代理，再点击更新重试' : '更新失败，请重试' });
    } finally {
      this.geoUpdatingId = '';
      this.refreshGeoStatuses();
    }
  }

  private async deleteSmartModel(): Promise<void> {
    if (this.geoUpdatingId.length > 0) { return; }
    this.geoUpdatingId = 'model';
    try {
      const error = this.orchestrator.deleteGeoAsset('model');
      if (error.length > 0) { promptAction.showToast({ message: error }); return; }
      promptAction.showToast({ message: '模型已删除，自动模式会改用延迟选点' });
    } catch (e) {
      promptAction.showToast({ message: '删除失败，请重试' });
    } finally {
      this.geoUpdatingId = '';
      this.refreshGeoStatuses();
    }
  }



  // ── UI ────────────────────────────────────────────────────────────

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column().width('100%').height('100%')
        .linearGradient({ angle: 180, colors: [[TunBoxColors.bgGradientStart(this.themeRevision), 0.0], [TunBoxColors.bgGradientEnd(this.themeRevision), 1.0]] })
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])

      Stack({ alignContent: Alignment.Top }) {
        Scroll() {
          Column({ space: 14 }) {
            Column({ space: 10 }) {
              this.SectionHeader($r('app.media.ic_settings'), '外观与桌面卡片')
              Row() {
                Text('主题跟随系统')
                  .fontSize(14).fontColor(TunBoxTextColors.primaryFor(this.themeRevision)).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.themeMode === AppThemeMode.SYSTEM })
                  .selectedColor(TunBoxColors.primaryFor(this.themeRevision))
                  .onChange((v: boolean): void => this.setFollowSystemTheme(v))
              }.width('100%').alignItems(VerticalAlign.Center)
              Text('关闭后由主页太阳按钮手动切换深浅色。')
                .fontSize(11).fontColor(TunBoxTextColors.mutedFor(this.themeRevision)).width('100%')
              Divider().color(TunBoxColors.cardBorder(this.themeRevision))
              Row() {
                Text('悬浮电源按钮')
                  .fontSize(14).fontColor(TunBoxTextColors.primaryFor(this.themeRevision)).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.floatingQuickLaunchEnabled })
                  .selectedColor(TunBoxColors.primaryFor(this.themeRevision))
                  .onChange((v: boolean): void => this.setFloatingQuickLaunchEnabled(v))
              }.width('100%').alignItems(VerticalAlign.Center)
              Text('开启后，在页面右侧、底栏上方显示快捷电源。')
                .fontSize(11).fontColor(TunBoxTextColors.mutedFor(this.themeRevision)).width('100%')
              Divider().color(TunBoxColors.cardBorder(this.themeRevision))
              LauncherIconPicker({ themeRevision: this.themeRevision })
              Divider().color(TunBoxColors.cardBorder(this.themeRevision))
              Row() {
                Text('减少首页动效').fontSize(14).layoutWeight(1)
                  .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
                Toggle({ type: ToggleType.Switch, isOn: this.reduceMotion })
                  .accessibilityText('减少首页动效')
                  .onChange((enabled: boolean): void => { this.setReduceMotion(enabled); })
              }.width('100%')
              Text('长按桌面上的 TunboxSub 图标，选择「卡片」添加。')
                .fontSize(11).fontColor(TunBoxTextColors.mutedFor(this.themeRevision)).width('100%')
            }
            .width('100%').padding(TunBoxGeometry.cardPadding)
            .borderRadius(TunBoxGeometry.cardRadius)
            .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
            .border({ width: 1, color: TunBoxColors.cardBorder(this.themeRevision) })

            Column({ space: 10 }) {
              this.SectionHeader($r('app.media.ic_route'), '连接与分流')
              this.SettingsLink($r('app.media.ic_apps'), '应用分流', (): string => this.appRoutingSummary,
                (): void => { router.pushUrl({ url: 'pages/AppRoutingPage' }); })
              Divider().color(TunBoxColors.cardBorder(this.themeRevision))
              this.SettingsLink($r('app.media.ic_route'), '网站分流',
                (): string => this.siteRoutingSummary,
                (): void => { router.pushUrl({ url: 'pages/SiteRoutingPage' }); })
              Divider().color(TunBoxColors.cardBorder(this.themeRevision))
              this.SettingsLink($r('app.media.ic_route'), '链式代理', (): string => '选择入口节点和出口节点',
                (): void => { router.pushUrl({ url: 'pages/ProxyChainPage' }); })
              Divider().color(TunBoxColors.cardBorder(this.themeRevision))
              this.SettingsLink($r('app.media.ic_route'), '路由与规则', (): string => this.adRulesSummary,
                (): void => { this.openRulesPage(); })
              Divider().color(TunBoxColors.cardBorder(this.themeRevision))
              this.SettingsLink($r('app.media.ic_apps'), '功能模块', (): string => '红果短剧去广告与广告域名采集',
                (): void => { router.pushUrl({ url: 'pages/FeatureModulesPage' }); })
              Divider().color(TunBoxColors.cardBorder(this.themeRevision))
              this.SettingsLink($r('app.media.ic_route'), 'Tailscale', (): string => '连接私有网络与 MagicDNS',
                (): void => { router.pushUrl({ url: 'pages/TailscalePage' }); })
              Divider().color(TunBoxColors.cardBorder(this.themeRevision))
              this.SettingsLink($r('app.media.ic_chart'), 'DNS 查询', (): string => '查看内核 DNS 解析记录',
                (): void => { router.pushUrl({ url: 'pages/DnsQueryPage' }); })
              Divider().color(TunBoxColors.cardBorder(this.themeRevision))
              this.SettingsLink($r('app.media.ic_doc'), '实时日志', (): string => '查看连接走代理还是直连',
                (): void => { router.pushUrl({ url: 'pages/RouteLogsPage' }); })
              Divider().color(TunBoxColors.cardBorder(this.themeRevision))
              Row() {
                Text('IPv6 双栈')
                  .fontSize(14).fontColor(TunBoxTextColors.primaryFor(this.themeRevision)).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.ipv6Enabled })
                  .selectedColor(TunBoxColors.primaryFor(this.themeRevision))
                  .enabled(!this.networkApplying)
                  .onChange((v: boolean): void => { this.ipv6Enabled = v; this.updateNetworkDraft(); })
              }.width('100%').alignItems(VerticalAlign.Center)
              Text('IPv6 也走代理；关闭则纯 IPv4。')
                .fontSize(11).fontColor(TunBoxTextColors.mutedFor(this.themeRevision)).width('100%')

              Divider().color(TunBoxColors.cardBorder(this.themeRevision))

              Row() {
                Text('DNS 覆写')
                  .fontSize(14).fontColor(TunBoxTextColors.primaryFor(this.themeRevision)).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.dnsOverrideEnabled })
                  .selectedColor(TunBoxColors.primaryFor(this.themeRevision))
                  .enabled(!this.networkApplying)
                  .onChange((v: boolean): void => { this.dnsOverrideEnabled = v; this.updateNetworkDraft(); })
              }.width('100%').alignItems(VerticalAlign.Center)
              Text('开启后使用 TunboxSub 配置的加密上游（DoT）；关闭后优先保留订阅 DNS。')
                .fontSize(11).fontColor(TunBoxTextColors.mutedFor(this.themeRevision)).width('100%')
              if (this.networkPending > 0 || this.networkApplyResult.length > 0) {
                Text(this.networkPending > 0 ? this.networkPending + ' 项网络设置待应用' : this.networkApplyResult)
                  .fontSize(12).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
              }
              if (this.networkPending > 0 || this.networkRetry || this.networkApplying) {
                Button(this.networkApplying ? '正在应用…' : this.networkPending > 0 ? '应用网络设置' : '重试连接')
                  .height(36).fontSize(13).enabled(!this.networkApplying)
                  .onClick((): void => { this.applyNetworkSettings(); })
              }
            }
            .width('100%').padding(TunBoxGeometry.cardPadding)
            .borderRadius(TunBoxGeometry.cardRadius)
            .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
            .border({ width: 1, color: TunBoxColors.cardBorder(this.themeRevision) })

            Column({ space: 10 }) {
              this.SectionHeader($r('app.media.ic_globe'), '更新与维护')
              Row({ space: 8 }) {
                Text($r('app.string.settings_version_label'))
                  .fontSize(14).fontColor(TunBoxTextColors.primaryFor(this.themeRevision)).layoutWeight(1)
                Text(AppInfo.version())
                  .fontSize(13).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
                Button(this.updateBusy ? '检查中…' : '检查更新')
                  .fontSize(12).height(32)
                  .backgroundColor(TunBoxColors.primaryFor(this.themeRevision)).fontColor(TunBoxColors.textOnPrimaryFor(this.themeRevision))
                  .enabled(!this.updateBusy)
                  .onClick(() => this.checkForUpdate())
              }.width('100%')
              Text('构建编号 ' + AppInfo.buildId).fontSize(12).width('100%')
                .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision)).copyOption(CopyOptions.LocalDevice)
              if (this.updateStatus.length > 0) {
                Text(this.updateStatus).fontSize(12)
                  .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision)).width('100%')
              }
              Divider().color(TunBoxColors.cardBorder(this.themeRevision))
              Row({ space: 8 }) {
                Column({ space: 4 }) {
                  Text('Smart 选点模型').fontSize(14)
                    .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
                  Text(this.smartModelStatusText()).fontSize(11)
                    .fontColor(TunBoxTextColors.mutedFor(this.themeRevision))
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                Button(this.geoUpdatingId === 'model' ? '处理中…' : '更新')
                  .fontSize(12).height(32)
                  .backgroundColor(TunBoxColors.primaryFor(this.themeRevision)).fontColor(TunBoxColors.textOnPrimaryFor(this.themeRevision))
                  .enabled(this.geoUpdatingId.length === 0)
                  .onClick(() => this.updateAsset('model'))
                Button('删除').fontSize(12).height(32)
                  .backgroundColor(TunBoxColors.chipBg(this.themeRevision))
                  .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
                  .enabled(this.geoUpdatingId.length === 0)
                  .onClick(() => this.deleteSmartModel())
              }.width('100%').alignItems(VerticalAlign.Center)
              Divider().color(TunBoxColors.cardBorder(this.themeRevision))
              Column({ space: 6 }) {
                Row() {
                  Text('备份与恢复')
                    .fontSize(14).fontColor(TunBoxTextColors.primaryFor(this.themeRevision)).layoutWeight(1)
                  Image($r('app.media.ic_arrow_right'))
                    .width(16).height(16).fillColor(TunBoxColors.textMutedFor(this.themeRevision))
                }.width('100%').alignItems(VerticalAlign.Center)
                Text('使用 AES-256 加密导出订阅、节点与自定义规则。')
                  .fontSize(11).fontColor(TunBoxTextColors.mutedFor(this.themeRevision)).width('100%')
              }
              .width('100%')
              .padding({ top: 8, bottom: 8 })
              .onClick(() => {
                router.pushUrl({ url: 'pages/BackupPage' }).catch((): void => {
                  promptAction.showToast({ message: '打开备份页面失败，请重试' });
                });
              })
              Divider().color(TunBoxColors.cardBorder(this.themeRevision))
              Column({ space: 6 }) {
                Row() {
                  Text(this.collectingLogs ? '正在导出…' : '导出日志')
                    .fontSize(14).fontColor(TunBoxTextColors.primaryFor(this.themeRevision)).layoutWeight(1)
                  Image($r('app.media.ic_arrow_right'))
                    .width(16).height(16).fillColor(TunBoxColors.textMutedFor(this.themeRevision))
                }.width('100%').alignItems(VerticalAlign.Center)
                Text('可选择日期范围或导出全部。诊断日志会自动脱敏。')
                  .fontSize(11).fontColor(TunBoxTextColors.mutedFor(this.themeRevision)).width('100%')
              }
              .width('100%')
              .padding({ top: 8, bottom: 8 })
              .enabled(!this.collectingLogs)
              .onClick(() => this.chooseDiagnosticRange())
              Divider().color(TunBoxColors.cardBorder(this.themeRevision))
              this.SettingsLink($r('app.media.ic_shield'), '隐私与网络请求', (): string =>
                '查看出口查询、更新检查和日志分享使用的数据', (): void => {
                  promptAction.showDialog({
                    title: '隐私与网络请求',
                    message: '连接、切换出口或点按重试时，App 通过当前隧道向 ipify 查询出口 IP。数据页查询归属地时会将出口 IP 发送给 ipwho.is。\n\nApp 按更新检查间隔向 GitHub 查询 TunboxSub Release。订阅按各自的刷新设置请求订阅源，规则集按配置访问对应来源。\n\n诊断报告和脱敏实时日志用于分享排障。原始实时日志包含实际访问记录，需单独确认导出。',
                    buttons: [{ text: '知道了', color: $r('app.color.ui_text_blue') }]
                  }).catch((): void => {});
                })
            }
            .width('100%').padding(TunBoxGeometry.cardPadding)
            .borderRadius(TunBoxGeometry.cardRadius)
            .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
            .border({ width: 1, color: TunBoxColors.cardBorder(this.themeRevision) })

            // 页签页底部为悬浮 Dock 预留（契约：≥ TunBoxGeometry.dockClearance）
            Blank().height(TunBoxGeometry.dockClearance())
          }
          .width('100%')
          .padding({
            left: TunBoxGeometry.pagePadding, right: TunBoxGeometry.pagePadding,
            // 顶栏现在是浮层：首屏让出它的总高（滚动起来就从玻璃下面穿过）
            top: TunBoxGeometry.headerReserve() + 8, bottom: 24
          })
        }.edgeEffect(EdgeEffect.Spring)
        .fadingEdge(true, { fadingEdgeLength: LengthMetrics.vp(TunBoxGeometry.scrollFadeEdge) })
        .width('100%').height('100%')
        .scrollBar(BarState.Off)
        .align(Alignment.Top)

        // ── 顶栏浮层（底部页签页：无返回）：玻璃 + 下缘渐隐，内容从它下面滚过去 ──
        TopNavBar({ title: this.settingsTitle })
      }
      .width('100%').height('100%')
    }
    .width('100%').height('100%')
  }

  @Builder
  SectionHeader(icon: Resource, title: ResourceStr) {
    Row({ space: 8 }) {
      Image(icon).width(18).height(18).fillColor(TunBoxColors.primaryFor(this.themeRevision))
      Text(title).fontSize(15).fontWeight(FontWeight.Bold).fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
      Blank()
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  SettingsLink(icon: Resource, title: string, readDescription: () => string, onOpen: () => void) {
    Row({ space: 10 }) {
      Image(icon).width(16).height(16).fillColor(TunBoxColors.primaryFor(this.themeRevision))
      Column({ space: 3 }) {
        Text(title).fontSize(14).fontWeight(FontWeight.Medium)
          .fontColor(TunBoxTextColors.primaryFor(this.themeRevision)).width('100%')
        Text(readDescription()).fontSize(11)
          .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision)).width('100%')
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Image($r('app.media.ic_arrow_right'))
        .width(16).height(16).fillColor(TunBoxColors.textMutedFor(this.themeRevision))
    }
    .width('100%').constraintSize({ minHeight: 44 })
    .alignItems(VerticalAlign.Center)
    .onClick(onOpen)
  }


}

/**
 * 路由兼容入口（2026-10-17 UI 重构）：设置页内容已抽为 SettingsView，
 * 底部页签（MainPage）直接挂 SettingsView；外部深链仍走本 @Entry 页。
 */

@Entry
@Component
struct SettingsPage {
  @StorageLink('theme_revision') themeRevision: number = 0;
  private bridge: TabLifecycleBridge = new TabLifecycleBridge();

  onPageShow(): void {
    this.bridge.notifyShown();
  }

  build() {
    // @Entry 的 build 根必须是容器组件，故用 Stack 承载页签内容视图
    Stack() {
      SettingsView({ shownBridge: this.bridge })
    }
    .width('100%')
    .height('100%')
  }
}

import { common } from '@kit.AbilityKit';
import { TopNavBar } from '../components/TopNavBar';
import { TailscaleRouting } from '../commons/config/TailscaleRouting';
import { AppSettings } from '../commons/models/AppSettings';
import { ConnState, ConnectionOrchestrator } from '../commons/services/ConnectionOrchestrator';
import { SettingsService } from '../commons/services/SettingsService';
import { TailscaleDevice } from '../commons/services/TailscaleBackend';
import { TailscaleSession } from '../commons/services/TailscaleSession';
import { TunBoxColors, TunBoxGeometry } from '../theme/TunBoxTokens';
import { TunBoxTextColors } from '../theme/TextColors';

const STATUS_POLL_MS = 12000;
const STARTUP_POLL_MS = 2000;
const STARTUP_POLLS = 6;

@Entry
@Component
struct TailscalePage {
  @StorageLink('theme_revision') private themeRevision: number = 0;
  @State private tailscaleOn: boolean = false;
  @State private suffix: string = '';
  @State private subnetRoutes: string = '';
  @State private host: string = '';
  @State private login: string = '';
  @State private message: string = '';
  @State private available: boolean = false;
  @State private busy: boolean = false;
  @State private pendingApply: boolean = false;
  @State private vpnConnected: boolean = false;
  @State private ruleMode: boolean = false;
  @State private verified: boolean = false;
  @State private statusDetail: string = '';
  @State private checkingStatus: boolean = false;
  @State private backendState: string = '';
  @State private devices: TailscaleDevice[] = [];
  @State private devicesStale: boolean = false;
  @State private deviceLoadFailed: boolean = false;
  @State private deviceLimit: number = 30;
  @State private devicesExpanded: boolean = false;
  private shown: boolean = false;
  private statusTimer: number = -1;
  private statusViewRevision: number = 0;
  private startupPolls: number = 0;
  private configStamp: number = -1;
  private lastVerifiedAt: number = 0;
  private loginAt: number = 0;
  private verifiedHost: string = '';
  private visible: boolean = false;
  @State private savedEnabled: boolean = false;
  @State private savedSuffix: string = '';
  @State private savedSubnetRoutes: string = '';
  private readonly orchestrator: ConnectionOrchestrator = ConnectionOrchestrator.instance();
  private readonly vpnListener: () => void = (): void => {
    if (this.syncVpn()) { this.refreshStatus(); }
  };
  private readonly session = new TailscaleSession((url: string): void => {
    if (this.visible) {
      this.verified = false;
      this.statusDetail = '';
      this.login = url;
      this.loginAt = Date.now();
      this.message = '';
    }
  }, (host: string, detail: string): void => {
    if (this.visible) { this.recordVerification(host, detail); }
  });

  aboutToAppear(): void {
    this.visible = true;
    this.load();
  }

  onPageShow(): void {
    this.shown = true;
    this.startupPolls = 0;
    this.orchestrator.addListener(this.vpnListener);
    this.refreshStatus();
  }

  onPageHide(): void {
    this.shown = false;
    this.statusViewRevision++;
    this.orchestrator.removeListener(this.vpnListener);
    this.clearStatusTimer();
  }

  aboutToDisappear(): void {
    this.onPageHide();
    this.visible = false;
    this.login = '';
    this.session.close();
  }

  private async load(): Promise<void> {
    try {
      await SettingsService.init(getContext(this) as Context);
      const current = await SettingsService.load();
      this.savedEnabled = this.tailscaleOn = current.tailscaleEnabled;
      this.savedSuffix = this.suffix = current.tailscaleSuffix;
      this.savedSubnetRoutes = this.subnetRoutes = current.tailscaleSubnetRoutes;
      this.available = true;
      this.refreshStatus();
    } catch (_error) {
      this.message = '无法读取 Tailscale 设置。';
    }
  }

  private syncVpn(): boolean {
    this.vpnConnected = this.orchestrator.state === ConnState.CONNECTED;
    this.ruleMode = this.orchestrator.currentProxyMode() === 'rule';
    const config = this.vpnConnected && this.ruleMode ? this.orchestrator.kernelConfigSeq() : -1;
    if (config !== this.configStamp) {
      this.configStamp = config;
      this.startupPolls = 0;
      this.clearStatusTimer();
      this.resetVerification();
      this.session.close();
      return true;
    }
    return false;
  }

  private clearStatusTimer(): void {
    if (this.statusTimer >= 0) {
      clearTimeout(this.statusTimer);
      this.statusTimer = -1;
    }
  }

  private canRefreshStatus(): boolean {
    return this.visible && this.shown && !this.busy && this.savedEnabled
      && !this.pendingApply && this.vpnConnected && this.ruleMode;
  }

  private scheduleStatus(delay: number): void {
    this.clearStatusTimer();
    if (!this.canRefreshStatus()) { return; }
    this.statusTimer = setTimeout((): void => {
      this.statusTimer = -1;
      this.refreshStatus();
    }, delay);
  }

  private resetVerification(): void {
    this.verified = false;
    this.login = '';
    this.statusDetail = '';
    this.lastVerifiedAt = 0;
    this.loginAt = 0;
    this.backendState = '';
    this.devices = [];
    this.devicesStale = false;
    this.deviceLoadFailed = false;
    this.deviceLimit = 30;
    this.devicesExpanded = false;
  }

  private recordVerification(host: string, detail: string, at: number = Date.now()): void {
    if (at < this.lastVerifiedAt || (this.login.length > 0 && at < this.loginAt)) { return; }
    this.verified = true;
    this.login = '';
    this.loginAt = 0;
    this.statusDetail = detail;
    if (this.message.startsWith('可检查 MagicDNS') || this.message.startsWith('正在检查 Tailscale')
      || this.message.startsWith('正在检查 MagicDNS')) { this.message = ''; }
    this.lastVerifiedAt = at;
    if (host.length > 0) { this.verifiedHost = host; }
  }

  private async refreshStatus(): Promise<void> {
    this.syncVpn();
    if (!this.canRefreshStatus() || this.checkingStatus) { return; }
    this.clearStatusTimer();
    this.checkingStatus = true;
    const config = this.configStamp;
    const view = this.statusViewRevision;
    const current = (): boolean => this.visible && this.shown && config === this.configStamp
      && view === this.statusViewRevision;
    try {
      const observation = await this.session.observe(this.savedSuffix, this.verifiedHost,
        (getContext(this) as common.UIAbilityContext).cacheDir);
      if (!current()) { return; }
      this.deviceLoadFailed = observation.backend === null;
      if (observation.backend !== null) {
        const backend = observation.backend;
        this.backendState = backend.state;
        this.devicesStale = false;
        if (backend.state === 'running') {
          this.devices = backend.devices ?? [];
          this.recordVerification('', 'Tailscale 已接入私有网络');
        } else {
          this.devices = [];
          this.deviceLimit = 30;
          this.verified = false;
          this.lastVerifiedAt = 0;
          this.statusDetail = '';
          this.login = backend.state === 'needs-login' ? backend.authUrl ?? '' : '';
          this.loginAt = this.login.length > 0 ? Date.now() : 0;
        }
        return;
      }
      this.devicesStale = this.backendState === 'running';
      if (observation.invalidatedAt > 0 && observation.invalidatedAt >= this.lastVerifiedAt) {
        this.verified = false;
        this.statusDetail = '';
        this.lastVerifiedAt = observation.invalidatedAt;
      }
      if (observation.reachable) {
        this.recordVerification(observation.verifiedHost, observation.detail, observation.observedAt);
      }
    } catch (_error) {
      if (current()) {
        this.deviceLoadFailed = true;
        this.devicesStale = this.backendState === 'running';
      }
    } finally {
      this.checkingStatus = false;
      if (this.canRefreshStatus()) {
        if (!current()) {
          this.scheduleStatus(0);
        } else if ((this.backendState.length === 0 || this.backendState === 'connecting' || this.deviceLoadFailed)
          && this.startupPolls < STARTUP_POLLS) {
          this.startupPolls++;
          this.scheduleStatus(STARTUP_POLL_MS);
        } else {
          this.scheduleStatus(STATUS_POLL_MS);
        }
      }
    }
  }

  private connected(): boolean {
    return this.verified && this.vpnConnected && this.ruleMode && !this.pendingApply;
  }

  private statusLabel(): string {
    if (!this.available) { return '正在读取设置'; }
    if (!this.savedEnabled) { return '未启用'; }
    if (!this.vpnConnected) { return '等待 TunboxSub VPN'; }
    if (!this.ruleMode) { return '等待切换到规则模式'; }
    if (this.pendingApply) { return '等待应用设置'; }
    if (this.connected()) { return '已连接'; }
    if (this.login.length > 0 || this.backendState === 'needs-login') { return '等待授权'; }
    if (this.backendState === 'needs-approval') { return '等待管理员批准'; }
    if (this.backendState === 'connecting') { return '正在连接 Tailscale'; }
    return this.checkingStatus || this.busy ? '正在核对连接…' : '连接待验证';
  }

  private statusDescription(): string {
    if (this.connected()) { return this.statusDetail; }
    if (this.statusLabel() === '等待授权') {
      return this.login.length > 0 ? '登录后返回此页，状态会自动刷新。' : '正在等待 Tailscale 提供授权链接。';
    }
    if (this.backendState === 'needs-approval') { return '请由 Tailnet 管理员批准此设备。'; }
    if (this.statusLabel() === '连接待验证') { return '可检查 MagicDNS，或访问一台 Tailscale 设备后返回。'; }
    return '';
  }

  private dirty(): boolean {
    return this.tailscaleOn !== this.savedEnabled || TailscaleRouting.normalizeSuffix(this.suffix) !== this.savedSuffix
      || this.subnetRoutes.trim() !== this.savedSubnetRoutes;
  }

  private async apply(retry: boolean = false): Promise<void> {
    if (this.busy || !this.available || (!retry && !this.dirty())) { return; }
    const suffix = TailscaleRouting.normalizeSuffix(this.suffix);
    if (this.tailscaleOn && suffix.length > 0 && !TailscaleRouting.validSuffix(suffix)) {
      this.message = '请输入 Tailnet 的 DNS 后缀，例如 tail12345.ts.net。';
      return;
    }
    const routes = TailscaleRouting.parseSubnetRoutes(this.subnetRoutes);
    if (routes === null) {
      this.message = '请输入有效的私有 IPv4 网段（CIDR），例如 192.168.1.0/24，可用逗号分隔。';
      return;
    }
    const subnetRoutes = routes.join(', ');
    this.busy = true;
    this.message = '正在应用 Tailscale 设置…';
    this.resetVerification();
    this.session.close();
    try {
      const expected = (await this.orchestrator.authorityState()).connected;
      const enabled = this.tailscaleOn;
      await SettingsService.patchSettings((settings: AppSettings): void => {
        settings.tailscaleEnabled = enabled;
        settings.tailscaleSuffix = suffix;
        settings.tailscaleSubnetRoutes = subnetRoutes;
      });
      await SettingsService.flushNow();
      this.savedEnabled = enabled;
      this.savedSuffix = this.suffix = suffix;
      this.savedSubnetRoutes = this.subnetRoutes = subnetRoutes;
      this.pendingApply = expected;
      const restarted = await this.orchestrator.restartIfConnected('tailscale-settings');
      this.pendingApply = expected && !restarted;
      this.message = this.pendingApply ? '已保存。VPN 恢复未确认，请重试应用或从首页重新连接。'
        : restarted ? (enabled ? '已应用。Tailscale 将自动接入。' : '已停用 Tailscale。')
        : '已保存。TunboxSub 下次连接时生效。';
    } catch (_error) {
      this.message = '应用未确认，请重试。';
    } finally {
      this.busy = false;
      this.refreshStatus();
    }
  }

  private async check(host: string = ''): Promise<void> {
    this.syncVpn();
    if (this.busy || this.checkingStatus || this.pendingApply || this.dirty() || !this.savedEnabled) { return; }
    this.busy = true;
    this.message = host.length > 0 ? '正在检查 MagicDNS…' : '正在检查 Tailscale…';
    try {
      const result = await this.session.check(host);
      if (this.visible && this.login.length === 0) { this.message = this.connected() && host.length === 0 ? '' : result; }
    } catch (_error) {
      if (this.visible) { this.message = '未能检查 Tailscale，请重试。'; }
    } finally {
      this.busy = false;
      this.refreshStatus();
    }
  }

  private async openLogin(): Promise<void> {
    if (!this.session.current() || this.login.length === 0) {
      this.login = '';
      this.message = '连接已变更，请重新获取登录链接。';
      return;
    }
    try {
      const context = getContext(this) as common.UIAbilityContext;
      await context.startAbility({ action: 'ohos.want.action.viewData', uri: this.login });
    } catch (_error) {
      this.message = '无法打开浏览器，请确认已设置默认浏览器。';
    }
  }

  @Builder
  ConnectionStatus() {
    Row({ space: 11 }) {
      Row().width(10).height(10).borderRadius(5).backgroundColor(this.connected()
        ? TunBoxColors.success : TunBoxColors.primaryFor(this.themeRevision))
      Column({ space: 4 }) {
        Text(this.statusLabel()).width('100%').fontSize(19).fontWeight(FontWeight.Bold)
          .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
        if (this.statusDescription().length > 0) {
          Text(this.statusDescription()).width('100%').fontSize(12)
            .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
    }.width('100%').alignItems(VerticalAlign.Center).padding(16).borderRadius(TunBoxGeometry.cardRadius)
      .backgroundColor(this.connected()
        ? TunBoxColors.successTint : TunBoxColors.surfaceCard(this.themeRevision))
  }

  private deviceListMessage(): string {
    if (!this.vpnConnected) { return '连接 TunboxSub VPN 后查看设备。'; }
    if (!this.ruleMode) { return '切换到规则模式后查看设备。'; }
    if (this.pendingApply) { return '应用设置后查看设备。'; }
    if (this.deviceLoadFailed) { return '暂时无法读取设备列表，稍后会自动重试。'; }
    if (this.backendState === 'needs-login') { return '完成 Tailscale 授权后自动显示设备。'; }
    if (this.backendState === 'needs-approval') { return '设备获管理员批准后自动显示列表。'; }
    if (this.backendState === 'running') { return '当前没有可见的其他设备。'; }
    return '正在读取设备…';
  }

  @Builder
  TailnetDevices() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Text('Tailnet 设备').fontSize(17).fontWeight(FontWeight.Bold).layoutWeight(1)
          .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
        if (this.backendState === 'running') {
          Text(this.devicesStale ? '等待刷新' : this.devices.length + ' 台').fontSize(12)
            .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        }
        if (this.devices.length > 0) {
          Button(this.devicesExpanded ? '收起' : '展开', { type: ButtonType.Normal })
            .height(32).fontSize(13)
            .accessibilityText(this.devicesExpanded ? '收起 Tailnet 设备列表' : '展开 Tailnet 设备列表')
            .onClick((): void => { this.devicesExpanded = !this.devicesExpanded; })
        }
      }.width('100%')
      if (this.devices.length === 0) {
        Text(this.deviceListMessage())
          .width('100%').fontSize(13).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      }
      if (this.devicesExpanded) {
        ForEach(this.devices.slice(0, this.deviceLimit), (device: TailscaleDevice) => {
          Row({ space: 10 }) {
            Column({ space: 3 }) {
              Text(device.name).fontSize(15).fontWeight(FontWeight.Medium)
                .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
              Text(device.ips.join('\n')).fontSize(12).copyOption(CopyOptions.LocalDevice)
                .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            Text(this.devicesStale ? '待刷新' : device.online ? '在线' : '离线').fontSize(12)
              .fontColor(device.online && !this.devicesStale ? TunBoxColors.success
                : TunBoxTextColors.secondaryFor(this.themeRevision))
          }.width('100%').padding({ top: 7, bottom: 7 })
        }, (device: TailscaleDevice): string => device.name + '|' + device.ips.join('|') + '|' + device.online)
        if (this.devices.length > this.deviceLimit) {
          Button('显示更多设备').width('100%').height(40)
            .onClick((): void => { this.deviceLimit += 30; })
        }
      }
    }.width('100%').padding(16).borderRadius(TunBoxGeometry.cardRadius)
      .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
  }

  build() {
    Column() {
      TopNavBar({ title: 'Tailscale', hasBack: true })
      Scroll() {
        Column({ space: 14 }) {
          this.ConnectionStatus()
          Column({ space: 10 }) {
            Row() {
              Text('在 TunboxSub 内运行').fontSize(16).fontWeight(FontWeight.Medium).layoutWeight(1)
                .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
              Toggle({ type: ToggleType.Switch, isOn: this.tailscaleOn })
                .accessibilityText('启用 Tailscale').enabled(this.available && !this.busy)
                .selectedColor(TunBoxColors.primaryFor(this.themeRevision))
                .onChange((value: boolean): void => { this.tailscaleOn = value; })
            }.width('100%')
            Text('保存后，规则模式下开启 VPN 时会自动连接 Tailscale。其余流量继续走现有分流。')
              .fontSize(13).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
            Text('MagicDNS 后缀').fontSize(13).fontWeight(FontWeight.Medium).width('100%')
              .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
            TextInput({ text: this.suffix, placeholder: '例如 tail12345.ts.net，可稍后填写' })
              .maxLength(80).height(44).width('100%').enabled(!this.busy)
              .accessibilityText('Tailnet 的 MagicDNS 后缀')
              .onChange((value: string): void => { this.suffix = value; })
            Text('在 Tailscale 管理后台的 DNS 页可查到此后缀。访问设备时使用完整域名。')
              .fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
            Text('子网路由（可选）').fontSize(13).fontWeight(FontWeight.Medium).width('100%')
              .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
            TextInput({ text: this.subnetRoutes, placeholder: '例如 192.168.1.0/24' })
              .maxLength(1024).height(44).width('100%').enabled(this.available && !this.busy)
              .accessibilityText('Tailscale 子网路由')
              .onChange((value: string): void => { this.subnetRoutes = value; })
            Text('填写已在 Tailscale 管理后台批准的家庭网段，多项用逗号分隔。留空则不接管局域网。')
              .fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
            Button(this.pendingApply && !this.dirty() ? '重试应用' : '应用设置')
              .width('100%').height(44).enabled(this.available && !this.busy && (this.dirty() || this.pendingApply))
              .onClick((): void => { this.apply(this.pendingApply); })
            if (this.savedEnabled) {
              if (this.login.length > 0 && this.vpnConnected && this.ruleMode) {
                Button('打开 Tailscale 授权').width('100%').height(44)
                  .onClick((): void => { this.openLogin(); })
              } else {
                Button('重新检查').width('100%').height(44)
                  .backgroundColor(TunBoxColors.primaryFor(this.themeRevision))
                  .fontColor(TunBoxColors.textOnPrimaryFor(this.themeRevision))
                  .enabled(this.vpnConnected && this.ruleMode && !this.busy && !this.checkingStatus
                    && !this.dirty() && !this.pendingApply)
                  .onClick((): void => {
                    this.refreshStatus();
                  })
              }
            }
          }.width('100%').padding(16).borderRadius(TunBoxGeometry.cardRadius)
            .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
          if (this.savedEnabled && this.savedSuffix.length > 0) {
            Column({ space: 10 }) {
              if (this.savedSuffix.length > 0) {
                TextInput({ text: this.host, placeholder: '例如 nas.' + this.savedSuffix }).maxLength(253)
                  .width('100%').height(42).enabled(!this.busy).accessibilityText('待检查的设备域名')
                  .onChange((value: string): void => { this.host = value; })
                Button('检查 MagicDNS').width('100%').height(42)
                  .enabled(this.vpnConnected && this.ruleMode && !this.busy && !this.checkingStatus
                    && this.host.trim().length > 0 && !this.dirty() && !this.pendingApply)
                  .onClick((): void => { this.check(this.host.trim().toLowerCase().replace(/\.$/, '')); })
              }
            }.width('100%').padding(16).borderRadius(TunBoxGeometry.cardRadius)
              .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
          }
          if (this.message.length > 0) {
            Text(this.message).fontSize(13).width('100%').fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
          }
          if (this.savedEnabled) {
            this.TailnetDevices()
          }
        }.width('100%').constraintSize({ maxWidth: 720 }).padding(16)
      }.width('100%').layoutWeight(1).align(Alignment.Top)
    }.width('100%').height('100%').backgroundColor(TunBoxColors.bgGradientStart(this.themeRevision))
  }
}

import { common } from '@kit.AbilityKit';
import { TopNavBar } from '../components/TopNavBar';
import { TailscaleRouting } from '../commons/config/TailscaleRouting';
import { AppSettings } from '../commons/models/AppSettings';
import { ConnectionOrchestrator } from '../commons/services/ConnectionOrchestrator';
import { SettingsService } from '../commons/services/SettingsService';
import { TailscaleSession } from '../commons/services/TailscaleSession';
import { TunBoxColors, TunBoxGeometry } from '../theme/TunBoxTokens';
import { TunBoxTextColors } from '../theme/TextColors';

@Entry
@Component
struct TailscalePage {
  @StorageLink('theme_revision') private themeRevision: number = 0;
  @State private tailscaleOn: boolean = false;
  @State private suffix: string = '';
  @State private host: string = '';
  @State private login: string = '';
  @State private message: string = '';
  @State private available: boolean = false;
  @State private busy: boolean = false;
  @State private pendingApply: boolean = false;
  private visible: boolean = false;
  @State private savedEnabled: boolean = false;
  @State private savedSuffix: string = '';
  private readonly orchestrator: ConnectionOrchestrator = ConnectionOrchestrator.instance();
  private readonly session = new TailscaleSession((url: string): void => {
    if (this.visible) { this.login = url; }
  });

  aboutToAppear(): void {
    this.visible = true;
    this.load();
  }

  aboutToDisappear(): void {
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
      this.available = true;
    } catch (_error) {
      this.message = '无法读取 Tailscale 设置。';
    }
  }

  private dirty(): boolean {
    return this.tailscaleOn !== this.savedEnabled || TailscaleRouting.normalizeSuffix(this.suffix) !== this.savedSuffix;
  }

  private async apply(retry: boolean = false): Promise<void> {
    if (this.busy || !this.available || (!retry && !this.dirty())) { return; }
    const suffix = TailscaleRouting.normalizeSuffix(this.suffix);
    if (this.tailscaleOn && suffix.length > 0 && !TailscaleRouting.validSuffix(suffix)) {
      this.message = '请输入 Tailnet 的 DNS 后缀，例如 tail12345.ts.net。';
      return;
    }
    this.busy = true;
    this.message = '正在应用 Tailscale 设置…';
    this.login = '';
    this.session.close();
    try {
      const expected = (await this.orchestrator.authorityState()).connected;
      const enabled = this.tailscaleOn;
      await SettingsService.patchSettings((settings: AppSettings): void => {
        settings.tailscaleEnabled = enabled;
        settings.tailscaleSuffix = suffix;
      });
      await SettingsService.flushNow();
      this.savedEnabled = enabled;
      this.savedSuffix = this.suffix = suffix;
      this.pendingApply = expected;
      const restarted = await this.orchestrator.restartIfConnected('tailscale-settings');
      this.pendingApply = expected && !restarted;
      this.message = this.pendingApply ? '已保存。VPN 恢复未确认，请重试应用或从首页重新连接。'
        : restarted ? (enabled ? '已应用。首次使用请点「连接或授权」。' : '已停用 Tailscale。')
        : '已保存。TunboxSub 下次连接时生效。';
    } catch (_error) {
      this.message = '应用未确认，请重试。';
    } finally {
      this.busy = false;
    }
  }

  private async check(host: string = ''): Promise<void> {
    if (this.busy || this.pendingApply || this.dirty() || !this.savedEnabled) { return; }
    this.busy = true;
    this.message = host.length > 0 ? '正在检查 MagicDNS…' : '正在启动 Tailscale…';
    try {
      const result = await this.session.check(host);
      if (this.visible && result.length > 0) { this.message = result; }
    } catch (_error) {
      if (this.visible) { this.message = '未能检查 Tailscale，请重试。'; }
    } finally {
      this.busy = false;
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

  build() {
    Column() {
      TopNavBar({ title: 'Tailscale', hasBack: true })
      Scroll() {
        Column({ space: 14 }) {
          Column({ space: 10 }) {
            Row() {
              Text('在 TunboxSub 内运行').fontSize(16).fontWeight(FontWeight.Medium).layoutWeight(1)
                .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
              Toggle({ type: ToggleType.Switch, isOn: this.tailscaleOn })
                .accessibilityText('启用 Tailscale').enabled(this.available && !this.busy)
                .selectedColor(TunBoxColors.primaryFor(this.themeRevision))
                .onChange((value: boolean): void => { this.tailscaleOn = value; })
            }.width('100%')
            Text('在规则模式下，Tailscale IP 和指定的私网域名走 Tailscale，其余访问继续走现有分流。')
              .fontSize(13).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
            Text('MagicDNS 后缀').fontSize(13).fontWeight(FontWeight.Medium).width('100%')
              .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
            TextInput({ text: this.suffix, placeholder: '例如 tail12345.ts.net，可稍后填写' })
              .maxLength(80).height(44).width('100%').enabled(!this.busy)
              .accessibilityText('Tailnet 的 MagicDNS 后缀')
              .onChange((value: string): void => { this.suffix = value; })
            Text('在 Tailscale 管理后台的 DNS 页可查到此后缀。访问设备时使用完整域名。')
              .fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
            Button(this.pendingApply && !this.dirty() ? '重试应用' : '应用设置')
              .width('100%').height(44).enabled(this.available && !this.busy && (this.dirty() || this.pendingApply))
              .onClick((): void => { this.apply(this.pendingApply); })
            if (this.savedEnabled) {
              Button('连接或授权').width('100%').height(44)
                .backgroundColor(TunBoxColors.primaryFor(this.themeRevision))
                .fontColor(TunBoxColors.textOnPrimaryFor(this.themeRevision)).enabled(!this.busy && !this.dirty() && !this.pendingApply)
                .onClick((): void => { this.check(); })
              if (this.login.length > 0) {
                Button('打开 Tailscale 登录').width('100%').height(44)
                  .onClick((): void => { this.openLogin(); })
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
                  .enabled(!this.busy && this.host.trim().length > 0 && !this.dirty() && !this.pendingApply)
                  .onClick((): void => { this.check(this.host.trim().toLowerCase().replace(/\.$/, '')); })
              }
            }.width('100%').padding(16).borderRadius(TunBoxGeometry.cardRadius)
              .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
          }
          if (this.message.length > 0) {
            Text(this.message).fontSize(13).width('100%').fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
          }
        }.width('100%').constraintSize({ maxWidth: 720 }).padding(16)
      }.width('100%').layoutWeight(1).align(Alignment.Top)
    }.width('100%').height('100%').backgroundColor(TunBoxColors.bgGradientStart(this.themeRevision))
  }
}

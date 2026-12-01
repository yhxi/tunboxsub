import { promptAction } from '@kit.ArkUI';
import { TopNavBar } from '../components/TopNavBar';
import { MANUAL_NODE_TYPES, ManualNodeConfig, ManualNodeDraft } from '../commons/services/ManualNodeConfig';
import { SubscriptionService } from '../commons/services/SubscriptionService';
import { TunBoxColors, TunBoxGeometry } from '../theme/TunBoxTokens';
import { Ui } from '../theme/UiTokens';

const LABELS: string[] = ['VLESS', 'VMess', 'SOCKS5', 'Shadowsocks', 'Trojan', 'Hysteria2', 'HTTP'];

@Entry
@Component
struct NodeEditPage {
  @StorageLink('theme_revision') themeRevision: number = 0;
  @State private linkMode: boolean = true;
  @State private link: string = '';
  @State private draft: ManualNodeDraft = new ManualNodeDraft();
  @State private saving: boolean = false;
  @State private message: string = '';

  private async save(): Promise<void> {
    if (this.saving) { return; }
    this.message = '';
    let profile: string;
    let fileName: string;
    try {
      const proxy = this.linkMode ? ManualNodeConfig.fromLink(this.link) : ManualNodeConfig.fromDraft(this.draft);
      profile = ManualNodeConfig.profile(proxy);
      fileName = (proxy['name'] as string).replace(/[\x00-\x1f\\/:*?"<>|]/g, '_').slice(0, 120) + '.yaml';
    } catch (error) {
      this.message = (error as Error).message;
      return;
    }
    this.saving = true;
    try {
      const subscriptions = SubscriptionService.instance();
      await subscriptions.initForConnection(getContext(this) as Context);
      const added = await subscriptions.addLocalYaml(fileName, profile);
      if (added <= 0) { this.message = '节点保存失败，请检查参数'; return; }
      promptAction.showToast({ message: '已添加到首页订阅列表' });
      this.getUIContext().getRouter().back();
    } catch (_error) {
      this.message = '内核无法加载这个节点，请检查协议和参数';
    } finally {
      this.saving = false;
    }
  }

  private uuidType(): boolean { return this.draft.type === 'vless' || this.draft.type === 'vmess'; }

  private userType(): boolean { return this.draft.type === 'socks5' || this.draft.type === 'http'; }

  private webSocketType(): boolean {
    return this.draft.type === 'vless' || this.draft.type === 'vmess' || this.draft.type === 'trojan';
  }

  @Builder
  Field(label: string, value: string, change: (value: string) => void, type: InputType = InputType.Normal) {
    Column({ space: 5 }) {
      Text(label).width('100%').fontSize(12).fontColor(Ui.textSecondaryFor(this.themeRevision))
      TextInput({ text: value })
        .height(42).width('100%').fontSize(14).type(type)
        .backgroundColor(Ui.inputBackground(this.themeRevision)).borderRadius(10)
        .fontColor(Ui.textPrimaryFor(this.themeRevision)).onChange(change)
    }.width('100%')
  }

  @Builder
  AddManualForm() {
    Column({ space: 12 }) {
      Select(LABELS.map((label: string): SelectOption => ({ value: label })))
        .selected(MANUAL_NODE_TYPES.indexOf(this.draft.type))
        .width('100%').accessibilityText('节点协议')
        .onSelect((index: number): void => {
          if (index >= 0 && index < MANUAL_NODE_TYPES.length) { this.draft.type = MANUAL_NODE_TYPES[index]; }
        })
      this.Field('节点名称（可选）', this.draft.name, (value: string): void => { this.draft.name = value; })
      this.Field('服务器地址', this.draft.server, (value: string): void => { this.draft.server = value; })
      this.Field('端口', this.draft.port, (value: string): void => { this.draft.port = value; }, InputType.Number)
      if (this.uuidType()) {
        this.Field('UUID', this.draft.uuid, (value: string): void => { this.draft.uuid = value; })
      } else {
        if (this.userType()) {
          this.Field('用户名（可选）', this.draft.username, (value: string): void => { this.draft.username = value; })
        }
        this.Field(this.userType() ? '密码（可选）' : '密码', this.draft.password,
          (value: string): void => { this.draft.password = value; }, InputType.Password)
      }
      if (this.draft.type === 'ss') {
        this.Field('加密方式', this.draft.cipher, (value: string): void => { this.draft.cipher = value; })
      } else {
        if (this.draft.type !== 'trojan' && this.draft.type !== 'hysteria2') {
          Row() {
            Text('TLS').layoutWeight(1).fontSize(13).fontColor(Ui.textPrimaryFor(this.themeRevision))
            Toggle({ type: ToggleType.Switch, isOn: this.draft.tls })
              .onChange((enabled: boolean): void => { this.draft.tls = enabled; })
          }.width('100%')
        }
        if (this.draft.type !== 'socks5') {
          this.Field('SNI（可选）', this.draft.serverName,
            (value: string): void => { this.draft.serverName = value; })
        }
      }
      if (this.webSocketType()) {
        Select([{ value: 'TCP' }, { value: 'WebSocket' }])
          .selected(this.draft.network === 'ws' ? 1 : 0).width('100%').accessibilityText('传输协议')
          .onSelect((index: number): void => { this.draft.network = index === 1 ? 'ws' : 'tcp'; })
        if (this.draft.network === 'ws') {
          this.Field('WebSocket 路径', this.draft.wsPath, (value: string): void => { this.draft.wsPath = value; })
          this.Field('WebSocket Host（可选）', this.draft.wsHost, (value: string): void => { this.draft.wsHost = value; })
        }
      }
      if (this.draft.type === 'vless') {
        this.Field('Flow（可选）', this.draft.flow, (value: string): void => { this.draft.flow = value; })
        this.Field('REALITY 公钥（可选）', this.draft.realityKey,
          (value: string): void => { this.draft.realityKey = value; })
        if (this.draft.realityKey.trim().length > 0) {
          this.Field('REALITY Short ID（可选）', this.draft.shortId,
            (value: string): void => { this.draft.shortId = value; })
        }
      }
    }.width('100%')
  }

  build() {
    Column() {
      TopNavBar({ title: '新增节点', hasBack: true })
      Scroll() {
        Column({ space: 12 }) {
          Row({ space: 8 }) {
            Button('粘贴链接').layoutWeight(1).height(38)
              .backgroundColor(this.linkMode ? TunBoxColors.primaryFor(this.themeRevision) : Ui.surfaceMuted(this.themeRevision))
              .fontColor(this.linkMode ? TunBoxColors.textOnPrimaryFor(this.themeRevision) : Ui.textPrimaryFor(this.themeRevision))
              .onClick((): void => { this.linkMode = true; this.message = ''; })
            Button('手动填写').layoutWeight(1).height(38)
              .backgroundColor(this.linkMode ? Ui.surfaceMuted(this.themeRevision) : TunBoxColors.primaryFor(this.themeRevision))
              .fontColor(this.linkMode ? Ui.textPrimaryFor(this.themeRevision) : TunBoxColors.textOnPrimaryFor(this.themeRevision))
              .onClick((): void => { this.linkMode = false; this.message = ''; })
          }.width('100%')
          if (this.linkMode) {
            TextArea({ placeholder: '粘贴 VLESS、VMess、SOCKS5、SS 等节点链接', text: this.link })
              .width('100%').height(112).fontSize(14).borderRadius(12)
              .backgroundColor(Ui.inputBackground(this.themeRevision)).fontColor(Ui.textPrimaryFor(this.themeRevision))
              .onChange((value: string): void => { this.link = value; })
          } else {
            this.AddManualForm()
          }
          if (this.message.length > 0) {
            Text(this.message).width('100%').fontSize(13).fontColor(Ui.warning)
          }
          Button(this.saving ? '正在保存…' : '保存节点')
            .height(42).width('100%').backgroundColor(TunBoxColors.primaryFor(this.themeRevision))
            .enabled(!this.saving).onClick((): void => { this.save(); })
        }
        .enabled(!this.saving)
        .width('100%').padding({ left: TunBoxGeometry.pagePadding, right: TunBoxGeometry.pagePadding, top: 12, bottom: 24 })
      }.width('100%').layoutWeight(1).align(Alignment.Top)
    }.width('100%').height('100%').backgroundColor(TunBoxColors.bgGradientStart(this.themeRevision))
  }
}

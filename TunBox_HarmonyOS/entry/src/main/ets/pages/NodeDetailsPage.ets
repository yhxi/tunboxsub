import { promptAction } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { TopNavBar } from '../components/TopNavBar';
import { ProfileProxyChainStore } from '../commons/services/ProfileProxyChainStore';
import { SubscriptionService } from '../commons/services/SubscriptionService';
import { ProfileRepository } from '../commons/tunbox/ProfileRepository';
import { NodeTruth } from '../commons/tunbox/NodeTruth';
import { coreBridge } from '../core/CoreBridge';
import { TunBoxColors, TunBoxGeometry } from '../theme/TunBoxTokens';
import { Ui } from '../theme/UiTokens';

class NodeDetailField {
  label: string;
  value: string;
  secret: boolean;

  constructor(label: string, value: string, secret: boolean) {
    this.label = label;
    this.value = value;
    this.secret = secret;
  }
}

@Entry
@Component
struct NodeDetailsPage {
  @StorageLink('theme_revision') themeRevision: number = 0;
  @State private name: string = '';
  @State private source: string = '';
  @State private entries: NodeDetailField[] = [];
  @State private loading: boolean = true;
  @State private partial: boolean = false;
  @State private showSecrets: boolean = false;

  aboutToAppear(): void { this.load(); }

  onPageHide(): void { this.showSecrets = false; }

  private async copyValue(value: string, hidden: boolean = false): Promise<void> {
    if (hidden) {
      promptAction.showToast({ message: '请先显示凭据' });
      return;
    }
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, value);
      await pasteboard.getSystemPasteboard().setData(data);
      promptAction.showToast({ message: '已复制' });
    } catch (_error) {
      promptAction.showToast({ message: '复制失败，请重试' });
    }
  }

  private async load(): Promise<void> {
    try {
      const params = this.getUIContext().getRouter().getParams() as Record<string, Object>;
      this.name = typeof params['nodeName'] === 'string' ? params['nodeName'] as string : '';
      let profileId = typeof params['profileId'] === 'string' ? params['profileId'] as string : '';
      let lookup = typeof params['originalName'] === 'string' ? params['originalName'] as string : this.name;
      if (lookup.length === 0) { lookup = this.name; }
      const subscriptions = SubscriptionService.instance();
      await subscriptions.initForConnection(getContext(this) as Context);
      const chain = ProfileProxyChainStore.load(profileId);
      if (chain.enabled && chain.exitProfileId.length > 0 && this.name === chain.kernelExit()) {
        profileId = chain.exitProfileId;
        lookup = chain.exit;
        this.name = lookup;
      }
      this.source = subscriptions.subscriptions.find(sub => sub.id === profileId)?.name ?? '';
      if (ProfileRepository.exists(profileId)) {
        const base = await coreBridge.getProfileBase(ProfileRepository.pathOf(profileId));
        const proxies = base.config['proxies'];
        if (Array.isArray(proxies)) {
          const proxy = (proxies as Record<string, Object>[]).find(node =>
            node !== null && (node['name'] === lookup || node['name'] === this.name));
          if (proxy !== undefined) {
            this.entries = this.describe(proxy);
            return;
          }
        }
      }
      const local = subscriptions.nodesOf(profileId).find(node => node.name === this.name || node.originalName === lookup);
      const fallback = NodeTruth.scope(profileId).model?.findNode(this.name);
      const fields: NodeDetailField[] = [];
      this.add(fields, '协议', local?.proxyType || fallback?.type || '');
      this.add(fields, '服务器', local?.server || '');
      if (local !== undefined && local.port > 0) { this.add(fields, '端口', local.port); }
      this.add(fields, '传输', local?.network || '');
      this.entries = fields;
      this.partial = true;
    } catch (_error) {
      this.partial = true;
    } finally {
      this.loading = false;
    }
  }

  private add(fields: NodeDetailField[], label: string, value: Object | undefined, secret: boolean = false): void {
    if (typeof value === 'boolean') {
      fields.push(new NodeDetailField(label, value ? '开启' : '关闭', secret));
    } else if (typeof value === 'number' || (typeof value === 'string' && value.length > 0)) {
      fields.push(new NodeDetailField(label, String(value), secret));
    }
  }

  private nested(proxy: Record<string, Object>, key: string): Record<string, Object> {
    const value = proxy[key];
    return value !== null && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, Object> : {};
  }

  private describe(proxy: Record<string, Object>): NodeDetailField[] {
    const fields: NodeDetailField[] = [];
    this.add(fields, '协议', proxy['type']);
    this.add(fields, '服务器', proxy['server']);
    this.add(fields, '端口', proxy['port']);
    this.add(fields, '传输', proxy['network']);
    this.add(fields, 'UDP', proxy['udp']);
    this.add(fields, 'TLS', proxy['tls']);
    this.add(fields, 'SNI', proxy['servername'] ?? proxy['sni']);
    this.add(fields, 'Flow', proxy['flow']);
    this.add(fields, '客户端指纹', proxy['client-fingerprint']);
    this.add(fields, '加密方式', proxy['cipher']);
    this.add(fields, '拨号代理', proxy['dialer-proxy']);
    const reality = this.nested(proxy, 'reality-opts');
    this.add(fields, 'REALITY 公钥', reality['public-key']);
    this.add(fields, 'REALITY Short ID', reality['short-id']);
    this.add(fields, 'REALITY Spider X', reality['spider-x']);
    const ws = this.nested(proxy, 'ws-opts');
    this.add(fields, 'WebSocket 路径', ws['path']);
    const headers = this.nested(ws, 'headers');
    this.add(fields, 'WebSocket Host', headers['Host'] ?? headers['host']);
    this.add(fields, 'gRPC 服务名', this.nested(proxy, 'grpc-opts')['grpc-service-name']);
    this.add(fields, 'UUID', proxy['uuid'], true);
    this.add(fields, '用户名', proxy['username'], true);
    this.add(fields, '密码', proxy['password'], true);
    return fields;
  }

  build() {
    Column() {
      TopNavBar({ title: '节点详情', hasBack: true })
      Scroll() {
        Column({ space: 12 }) {
          if (this.name.length > 0) {
            Column({ space: 4 }) {
              Text(this.name).width('100%').fontSize(18).fontWeight(FontWeight.Bold)
                .fontColor(Ui.textPrimaryFor(this.themeRevision))
                .gesture(TapGesture({ count: 2 }).onAction((): void => { this.copyValue(this.name); }))
              if (this.source.length > 0) {
                Text(this.source).width('100%').fontSize(12).fontColor(Ui.textSecondaryFor(this.themeRevision))
                  .gesture(TapGesture({ count: 2 }).onAction((): void => { this.copyValue(this.source); }))
              }
            }.width('100%')
          }
          if (this.entries.length > 0) {
            Column({ space: 0 }) {
              ForEach(this.entries, (field: NodeDetailField) => {
                Column({ space: 4 }) {
                  Text(field.label).width('100%').fontSize(12).fontColor(Ui.textSecondaryFor(this.themeRevision))
                  Text(field.secret && !this.showSecrets ? '••••••••' : field.value)
                    .width('100%').fontSize(14).fontColor(Ui.textPrimaryFor(this.themeRevision))
                    .wordBreak(WordBreak.BREAK_ALL)
                }.width('100%').padding({ top: 7, bottom: 7 })
                  .gesture(TapGesture({ count: 2 }).onAction((): void => {
                    this.copyValue(field.value, field.secret && !this.showSecrets);
                  }))
              }, (field: NodeDetailField): string => field.label)
            }.width('100%').padding(14).borderRadius(TunBoxGeometry.cardRadius)
              .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
            Text('双击字段可复制').width('100%').fontSize(12).fontColor(Ui.textSecondaryFor(this.themeRevision))
          }
          if (this.entries.some(field => field.secret)) {
            Button(this.showSecrets ? '隐藏凭据' : '显示凭据')
              .width('100%').height(40).backgroundColor(Ui.surfaceMuted(this.themeRevision))
              .fontColor(Ui.primaryFor(this.themeRevision))
              .onClick((): void => { this.showSecrets = !this.showSecrets; })
          }
          if (this.loading || this.partial) {
            Text(this.loading ? '正在读取节点…' : '当前配置仅提供以上节点信息')
              .width('100%').fontSize(13).fontColor(Ui.textSecondaryFor(this.themeRevision))
          }
        }.width('100%').padding({ left: TunBoxGeometry.pagePadding, right: TunBoxGeometry.pagePadding, top: 12, bottom: 24 })
      }.width('100%').layoutWeight(1).align(Alignment.Top)
    }.width('100%').height('100%').backgroundColor(TunBoxColors.bgGradientStart(this.themeRevision))
  }
}

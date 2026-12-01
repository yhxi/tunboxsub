/**
 * TunBox 2x4 信息桌面服务卡片。
 * 展示 VPN 状态、当前节点、内存、实时上下行速率和缓存的公网 IP。
 * 公网 IP 仅在用户明确刷新、缓存过期的低频刷新或 VPN 切换成功后由服务端更新。
 */
let infoCardStorage = new LocalStorage();

@Entry(infoCardStorage)
@Component
struct InfoCard {
  @LocalStorageProp('stateCode') stateCode: string = 'disconnected';
  @LocalStorageProp('stateLabel') stateLabel: string = '未连接';
  @LocalStorageProp('nodeName') nodeName: string = '未选择节点';
  @LocalStorageProp('actionLabel') actionLabel: string = '连接';
  @LocalStorageProp('busy') busy: boolean = false;
  @LocalStorageProp('memoryText') memoryText: string = '--';
  @LocalStorageProp('publicIp') publicIp: string = '--';
  @LocalStorageProp('uploadSpeedText') uploadSpeedText: string = '0 B/s';
  @LocalStorageProp('downloadSpeedText') downloadSpeedText: string = '0 B/s';
  @LocalStorageProp('accessibilityLabel') accessibilityLabel: string = 'TunboxSub 信息卡片，未连接';

  private statusColor(): ResourceColor {
    if (this.stateCode === 'connected') {
      return $r('app.color.form_status_connected');
    }
    if (this.stateCode === 'connecting' || this.stateCode === 'disconnecting' || this.stateCode === 'recovering') {
      return $r('app.color.form_status_busy');
    }
    if (this.stateCode === 'failed') {
      return $r('app.color.form_status_failed');
    }
    return $r('app.color.form_status_idle');
  }

  private toggleVpn(): void {
    if (this.stateCode === 'no_node') {
      postCardAction(this, {
        'action': 'router',
        'abilityName': 'EntryAbility',
        'params': { 'targetPage': 'pages/SubscriptionPage' }
      });
      return;
    }
    // 与 2×2 卡片共用后台 VPN 宿主。
    postCardAction(this, {
      'action': 'call',
      'abilityName': 'QuickToggleAbility',
      'params': { 'method': 'toggleVpnFromCard' }
    });
  }

  private refreshPublicIp(): void {
    if (this.busy) {
      return;
    }
    postCardAction(this, {
      'action': 'message',
      'params': { 'command': 'refresh_public_ip' }
    });
  }

  build() {
    Column({ space: 5 }) {
      Row({ space: 6 }) {
        Text($r('app.string.app_name'))
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.form_text_primary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Row()
          .width(6)
          .height(6)
          .borderRadius(3)
          .backgroundColor(this.statusColor())
          .accessibilityDescription(this.stateLabel)
        Text(this.stateLabel)
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.form_text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Button(this.actionLabel)
          .height(26)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.form_button_text'))
          .backgroundColor(this.stateCode === 'connected' ? $r('app.color.form_button_connected')
            : $r('app.color.form_button_background'))
          .borderRadius(9)
          .accessibilityDescription(this.accessibilityLabel)
          .onClick(() => { this.toggleVpn(); })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Column({ space: 3 }) {
        Row({ space: 8 }) {
          Text($r('app.string.form_current_node'))
            .width(72)
            .fontSize(12)
            .fontColor($r('app.color.form_text_secondary'))
          Text(this.nodeName)
            .layoutWeight(1)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.form_text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')

        Row({ space: 8 }) {
          Row({ space: 4 }) {
            Text($r('app.string.form_memory_usage'))
              .fontSize(12)
              .fontColor($r('app.color.form_text_secondary'))
            Text(this.memoryText)
              .fontSize(13)
              .fontColor($r('app.color.form_text_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .layoutWeight(1)
          .alignItems(VerticalAlign.Center)
          Row({ space: 4 }) {
            Text($r('app.string.form_traffic_speed'))
              .fontSize(12)
              .fontColor($r('app.color.form_text_secondary'))
            Text(`↓ ${this.downloadSpeedText}`)
              .fontSize(13)
              .fontColor($r('app.color.form_download_speed'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(`↑ ${this.uploadSpeedText}`)
              .fontSize(13)
              .fontColor($r('app.color.form_upload_speed'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .layoutWeight(2)
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Row({ space: 8 }) {
          Text($r('app.string.form_public_ip'))
            .width(72)
            .fontSize(12)
            .fontColor($r('app.color.form_text_secondary'))
          Text(this.publicIp)
            .layoutWeight(1)
            .fontSize(13)
            .fontColor($r('app.color.form_text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Button($r('app.string.form_refresh'))
            .height(23)
            .fontSize(11)
            .fontColor($r('app.color.form_button_background'))
            .backgroundColor($r('app.color.form_refresh_background'))
            .borderRadius(10)
            .enabled(!this.busy)
            .accessibilityDescription($r('app.string.form_refresh_accessibility'))
            .onClick(() => {
              this.refreshPublicIp();
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .padding({ left: 8, right: 8, top: 5, bottom: 5 })
      .backgroundColor($r('app.color.form_panel_background'))
      .borderRadius(10)
    }
    .width('100%')
    .height('100%')
    .padding({ left: 11, right: 11, top: 7, bottom: 7 })
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.form_background'))
    .borderWidth(1)
    .borderColor($r('app.color.form_outline'))
    .borderRadius(16)
    .accessibilityDescription(this.accessibilityLabel)
  }
}

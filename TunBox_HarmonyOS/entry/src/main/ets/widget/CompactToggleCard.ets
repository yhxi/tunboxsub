let compactCardStorage = new LocalStorage();
const ACTION_WIDTH = 54;

@Entry(compactCardStorage)
@Component
struct CompactToggleCard {
  @LocalStorageProp('stateCode') stateCode: string = 'disconnected';
  @LocalStorageProp('stateLabel') stateLabel: string = '未连接';
  @LocalStorageProp('busy') busy: boolean = false;

  private statusColor(): ResourceColor {
    if (this.stateCode === 'connected') { return $r('app.color.form_status_connected'); }
    if (this.busy) { return $r('app.color.form_status_busy'); }
    if (this.stateCode === 'failed') { return $r('app.color.form_status_failed'); }
    return $r('app.color.form_status_idle');
  }

  private canCancel(): boolean {
    return this.stateCode === 'connecting' || this.stateCode === 'recovering';
  }

  private thumbOffset(): number {
    if (this.stateCode === 'connected') { return 16; }
    return this.busy ? 8 : 0;
  }

  private trackColor(): ResourceColor {
    if (this.stateCode === 'connected') { return $r('app.color.form_status_connected'); }
    return this.busy ? $r('app.color.form_status_busy') : $r('app.color.form_switch_track');
  }

  private openHome(): void {
    postCardAction(this, {
      'action': 'router',
      'abilityName': 'EntryAbility',
      'params': { 'targetPage': 'pages/HomePage' }
    });
  }

  private sendAction(): void {
    // 桌面快照只负责显示。当前操作是否需要合并、取消、连接或断开由宿主判断。
    postCardAction(this, {
      'action': 'call',
      'abilityName': 'QuickToggleAbility',
      'params': { 'method': 'toggleVpnFromCard' }
    });
  }

  build() {
    Row({ space: 7 }) {
      Button({ type: ButtonType.Normal, stateEffect: false }) {
        Row({ space: 7 }) {
          Row()
            .width(7)
            .height(7)
            .borderRadius(4)
            .backgroundColor(this.statusColor())
            .animation({ duration: 180, curve: Curve.EaseOut })
          Text(this.stateLabel)
            .layoutWeight(1)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.form_text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
      .layoutWeight(1)
      .height('100%')
      .padding(0)
      .backgroundColor(Color.Transparent)
      .accessibilityText('打开 TunboxSub 首页')
      .accessibilityDescription(this.stateLabel)
      .onClick(() => { this.openHome(); })

      Button({ type: ButtonType.Normal, stateEffect: false }) {
        Row() {
          Stack({ alignContent: Alignment.Center }) {
            if (this.canCancel()) {
              Row().width(5).height(5).borderRadius(1)
                .backgroundColor($r('app.color.form_status_busy'))
            }
          }
            .width(16)
            .height(16)
            .borderRadius(8)
            .backgroundColor($r('app.color.form_button_text'))
            .translate({ x: this.thumbOffset() })
            .animation({ duration: 240, curve: Curve.FastOutSlowIn })
        }
        .width(38)
        .height(22)
        .padding({ left: 3, right: 3 })
        .borderRadius(11)
        .justifyContent(FlexAlign.Start)
        .alignItems(VerticalAlign.Center)
        .backgroundColor(this.trackColor())
        .animation({ duration: 180, curve: Curve.EaseOut })
      }
      .width(ACTION_WIDTH)
      .height('100%')
      .padding(0)
      .backgroundColor(Color.Transparent)
      .accessibilityText('VPN 开关')
      .accessibilityDescription(this.stateLabel)
      .stateStyles({
        pressed: {
          .scale({ x: 0.93, y: 0.93 })
        },
        normal: {
          .scale({ x: 1, y: 1 })
        }
      })
      .onClick(() => { this.sendAction(); })
    }
    .width('100%')
    .height('100%')
    .padding({ left: 11, right: 8 })
    .alignItems(VerticalAlign.Center)
    .borderWidth(1)
    .borderColor($r('app.color.form_outline'))
    .borderRadius(16)
    .backgroundColor($r('app.color.form_background'))
  }
}

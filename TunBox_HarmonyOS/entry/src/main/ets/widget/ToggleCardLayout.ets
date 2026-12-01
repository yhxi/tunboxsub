import { FormLatencyResult, FormLatencyStatus } from '../commons/models/FormLatencyResult';

const TRACK_WIDTH = 50;
const TRACK_INSET = 3;
const TRACK_HEIGHT = 24;
const THUMB_SIZE = 18;
const THUMB_TRAVEL = TRACK_WIDTH - TRACK_INSET * 2 - THUMB_SIZE;

@Component
export struct ToggleCardLayout {
  @Prop @Watch('readLatency') stateCode: string = 'disconnected';
  @Prop stateLabel: string = '未连接';
  @Prop @Watch('readLatency') nodeName: string = '未选择节点';
  @Prop actionLabel: string = '连接';
  @Prop busy: boolean = false;
  @Prop connectionMinutes: number = -1;
  @Prop @Watch('readLatency') proxyChainEntry: string = '';
  @Prop accessibilityLabel: string = 'TunboxSub，未连接，未选择节点，连接';
  @Prop cardStyle: string = 'classic';
  @Prop @Watch('readLatency') latencyPacket: string = '';
  @State private latencyStatus: string = '';
  @State private latencyMs: number = 0;
  onToggle: () => void = () => {};
  onEdit: () => void = () => {};
  onOpenHome: () => void = () => {};
  onOpenNodes: () => void = () => {};
  onTestLatency: () => void = () => {};
  private editLabel: Resource = $r('app.string.form_edit_title');
  private discardedLatency: string = '';

  aboutToAppear(): void {
    this.readLatency();
  }

  private readLatency(): void {
    this.latencyStatus = '';
    if (this.latencyPacket.length === 0 || this.latencyPacket === this.discardedLatency) { return; }
    const result = JSON.parse(this.latencyPacket) as FormLatencyResult;
    if (result.nodeName !== this.nodeName || result.stateCode !== this.stateCode
      || (result.proxyChainEntry ?? '') !== this.proxyChainEntry) {
      this.discardedLatency = this.latencyPacket;
      return;
    }
    this.latencyStatus = result.status;
    this.latencyMs = result.delayMs;
  }

  private canTestLatency(): boolean {
    return !this.busy && this.stateCode !== 'no_node' && this.nodeName.length > 0
      && this.nodeName !== '未选择节点' && this.nodeName !== '自动选择';
  }

  private latencyText(): Resource {
    if (this.latencyStatus === FormLatencyStatus.MEASURED) {
      return $r('app.string.form_latency_ms', this.latencyMs);
    }
    if (this.latencyStatus === FormLatencyStatus.TESTING) { return $r('app.string.form_latency_testing'); }
    if (this.latencyStatus === FormLatencyStatus.TIMEOUT) { return $r('app.string.form_latency_timeout'); }
    return $r('app.string.form_latency_unavailable');
  }

  private canCancel(): boolean {
    return this.stateCode === 'connecting' || this.stateCode === 'recovering';
  }

  private statusColor(): ResourceColor {
    if (this.stateCode === 'connected') { return $r('app.color.form_status_connected'); }
    if (this.busy) { return $r('app.color.form_status_busy'); }
    if (this.stateCode === 'failed') { return $r('app.color.form_status_failed'); }
    return this.cardStyle === 'classic' ? $r('app.color.form_status_idle') : $r('app.color.form_text_primary');
  }

  private controlColor(): ResourceColor {
    if (this.stateCode === 'connected') { return $r('app.color.form_button_connected'); }
    if (this.busy && !this.canCancel()) { return $r('app.color.form_button_disabled'); }
    return $r('app.color.form_button_background');
  }

  private thumbOffset(): number {
    if (this.stateCode === 'connected') { return THUMB_TRAVEL; }
    return this.busy ? THUMB_TRAVEL / 2 : 0;
  }

  private trackColor(): ResourceColor {
    if (this.stateCode === 'connected') { return $r('app.color.form_status_connected'); }
    return this.busy ? $r('app.color.form_status_busy') : $r('app.color.form_switch_track');
  }

  @Builder
  ClassicLayout() {
    Column({ space: 4 }) {
      Row({ space: 6 }) {
        Text($r('app.string.app_name'))
          .fontSize(11)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.form_text_primary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .accessibilityText(this.editLabel)
          .onClick(() => { this.onEdit(); })
        Row()
          .width(6)
          .height(6)
          .borderRadius(3)
          .backgroundColor(this.statusColor())
          .accessibilityDescription(this.stateLabel)
        Text(this.stateLabel)
          .fontSize(10)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.form_text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Column({ space: 3 }) {
        Text($r('app.string.form_current_node'))
          .fontSize(10)
          .fontColor($r('app.color.form_text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.nodeName)
          .width('100%')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.form_text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 8, right: 8, top: 6, bottom: 6 })
      .backgroundColor($r('app.color.form_panel_background'))
      .borderRadius(10)

      Button(this.actionLabel)
        .width('100%')
        .height(30)
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.form_button_text'))
        .backgroundColor(this.busy && !this.canCancel() ? $r('app.color.form_button_disabled')
          : this.stateCode === 'connected' ? $r('app.color.form_button_connected') : $r('app.color.form_button_background'))
        .borderRadius(12)
        .accessibilityDescription(this.accessibilityLabel)
        .onClick(() => {
          this.onToggle();
        })
    }
    .width('100%')
    .height('100%')
    .padding({ left: 9, right: 9, top: 8, bottom: 8 })
    .justifyContent(FlexAlign.SpaceBetween)
    .backgroundColor($r('app.color.form_background'))
    .borderWidth(1)
    .borderColor($r('app.color.form_outline'))
    .borderRadius(16)
    .accessibilityDescription(this.accessibilityLabel)
  }

  @Builder
  PowerLayout() {
    Column() {
      Text($r('app.string.app_name'))
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.form_text_primary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .accessibilityText(this.editLabel)
        .onClick(() => { this.onEdit(); })

      this.PowerControl()

      Column({ space: 2 }) {
        Text(this.stateLabel)
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.statusColor())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.nodeName)
          .fontSize(12)
          .fontColor($r('app.color.form_text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .padding({ left: 10, right: 10, top: 9, bottom: 9 })
    .justifyContent(FlexAlign.SpaceBetween)
    .backgroundColor(this.stateCode === 'connected'
      ? $r('app.color.form_toggle_connected_surface') : $r('app.color.form_toggle_idle_surface'))
    .borderWidth(1)
    .borderColor($r('app.color.form_outline'))
    .borderRadius(16)
  }

  @Builder
  SliderLayout() {
    Column() {
      Row({ space: 6 }) {
        Text($r('app.string.app_name'))
          .fontSize(12)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.form_text_primary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Row() {
          Image($r('app.media.ic_bolt'))
            .width(16)
            .height(16)
            .fillColor(this.latencyStatus === FormLatencyStatus.TESTING
              ? $r('app.color.form_status_busy') : $r('app.color.form_text_secondary'))
        }
        .width(32)
        .height('100%')
        .justifyContent(FlexAlign.End)
        .opacity(this.canTestLatency() ? 1 : 0.45)
        .accessibilityText($r('app.string.form_latency_test'))
        .onClick(() => {
          if (this.canTestLatency()) { this.onTestLatency(); }
        })
      }
      .width('100%')
      .height(26)
      .padding({ left: 4, right: 4 })
      .alignItems(VerticalAlign.Center)

      Row({ space: 4 }) {
        Row({ space: 5 }) {
          Row()
            .width(6)
            .height(6)
            .borderRadius(3)
            .backgroundColor(this.stateCode === 'disconnected' ? $r('app.color.form_status_idle') : this.statusColor())
          Column({ space: 2 }) {
            Text(this.stateLabel)
              .fontSize(16)
              .minFontSize(11)
              .maxFontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.form_text_primary'))
              .width('100%')
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (this.stateCode === 'connected' && this.connectionMinutes >= 0) {
              Text($r('app.string.form_elapsed_minutes', this.connectionMinutes))
                .fontSize(11)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.form_text_secondary'))
                .width('100%')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        }
        .layoutWeight(1)
        .alignItems(VerticalAlign.Center)
        this.SliderControl()
      }
      .width('100%')
      .padding({ left: 4, right: 2 })
      .alignItems(VerticalAlign.Center)

      Row({ space: 6 }) {
        Image($r('app.media.ic_network_outline'))
          .width(22)
          .height(22)
          .fillColor($r('app.color.form_text_secondary'))
        Column({ space: 2 }) {
          Row({ space: 4 }) {
            Text(this.stateCode === 'connected' && this.proxyChainEntry.length > 0
              ? $r('app.string.form_chain_exit') : $r('app.string.form_current_node'))
              .fontSize(10)
              .fontColor($r('app.color.form_text_secondary'))
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (this.latencyStatus.length > 0) {
              Text(this.latencyText())
                .fontSize(9)
                .fontColor(this.latencyStatus === FormLatencyStatus.MEASURED
                  ? $r('app.color.form_status_connected') : $r('app.color.form_text_secondary'))
                .maxLines(1)
            }
          }
          .width('100%')
          Text(this.proxyChainEntry.length > 0 && this.nodeName.endsWith(' · 链式出口')
            ? this.nodeName.slice(0, -' · 链式出口'.length) : this.nodeName)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.form_text_primary'))
            .width('100%')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.stateCode === 'connected' && this.proxyChainEntry.length > 0) {
            Text($r('app.string.form_chain_via', this.proxyChainEntry))
              .fontSize(9)
              .fontColor($r('app.color.form_text_secondary'))
              .width('100%')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .padding({ left: 9, right: 8, top: 7, bottom: 7 })
      .alignItems(VerticalAlign.Center)
      .backgroundColor($r('app.color.form_background'))
      .borderRadius(10)
      .accessibilityDescription($r('app.string.form_open_nodes'))
      .onClick(() => { this.onOpenNodes(); })
    }
    .width('100%')
    .height('100%')
    .padding({ left: 10, right: 10, top: 8, bottom: 10 })
    .justifyContent(FlexAlign.SpaceBetween)
    .backgroundColor(this.stateCode === 'connected'
      ? $r('app.color.form_toggle_connected_surface') : $r('app.color.form_toggle_idle_surface'))
    .borderWidth(1)
    .borderColor($r('app.color.form_outline'))
    .borderRadius(16)
    .onClick(() => { this.onOpenHome(); })
  }

  @Builder
  PowerControl() {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Column({ space: 3 }) {
        Stack({ alignContent: Alignment.Center }) {
          Image(this.stateCode === 'no_node' ? $r('app.media.ic_plus') : $r('app.media.ic_power'))
            .width(28)
            .height(28)
            .fillColor($r('app.color.form_button_text'))
        }
        .width(46)
        .height(46)
        .borderRadius(23)
        .backgroundColor(this.controlColor())

        Text(this.actionLabel)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.stateCode === 'disconnected'
            ? $r('app.color.form_download_speed') : this.statusColor())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
    }
    .width('78%')
    .padding(0)
    .backgroundColor(Color.Transparent)
    .accessibilityText(this.actionLabel)
    .accessibilityDescription(this.stateLabel)
    .onClick(() => { this.onToggle(); })
  }

  @Builder
  SliderControl() {
    if (this.stateCode === 'no_node') {
      Button(this.actionLabel)
        .constraintSize({ maxWidth: 62, minHeight: 42 })
        .padding({ left: 5, right: 5 })
        .fontSize(10)
        .fontColor($r('app.color.form_button_text'))
        .backgroundColor($r('app.color.form_button_background'))
        .borderRadius(16)
        .accessibilityDescription(this.stateLabel)
        .onClick(() => { this.onToggle(); })
    } else {
      Button({ type: ButtonType.Normal, stateEffect: false }) {
        Row() {
          Stack({ alignContent: Alignment.Center }) {
            if (this.canCancel()) {
              Row()
                .width(7)
                .height(7)
                .borderRadius(1)
                .backgroundColor($r('app.color.form_status_busy'))
            }
          }
          .width(THUMB_SIZE)
          .height(THUMB_SIZE)
          .borderRadius(THUMB_SIZE / 2)
          .backgroundColor($r('app.color.form_button_text'))
          .translate({ x: this.thumbOffset() })
          .animation({ duration: 240, curve: Curve.FastOutSlowIn })
        }
        .width(TRACK_WIDTH)
        .height(TRACK_HEIGHT)
        .padding({ left: TRACK_INSET, right: TRACK_INSET })
        .borderRadius(TRACK_HEIGHT / 2)
        .backgroundColor(this.trackColor())
        .animation({ duration: 180, curve: Curve.EaseOut })
        .alignItems(VerticalAlign.Center)
      }
      .width(TRACK_WIDTH + 8)
      .height(44)
      .padding(0)
      .backgroundColor(Color.Transparent)
      .opacity(this.busy && !this.canCancel() ? 0.55 : 1)
      .accessibilityText(this.actionLabel)
      .accessibilityDescription(this.stateLabel)
      .onClick(() => { this.onToggle(); })
    }
  }

  build() {
    if (this.cardStyle === 'classic') {
      this.ClassicLayout()
    } else if (this.cardStyle === 'slider') {
      this.SliderLayout()
    } else {
      this.PowerLayout()
    }
  }
}

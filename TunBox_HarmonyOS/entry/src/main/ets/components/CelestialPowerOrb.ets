import { vibrator } from '@kit.SensorServiceKit';
import { TunBoxColors, TunBoxMotion } from '../theme/TunBoxTokens';
import { ThemeService } from '../theme/ThemeService';
import { OrbLayout } from './CelestialOrbLayout';

const DIAL_SIZE: number = 226;
const DIAL_CENTER: number = DIAL_SIZE / 2;
const TRACK_RADIUS: number = 93;
const TICK_RADIUS: number = 106;
const ROTATION_IDLE_MS: number = 80000;
const ROTATION_ACTIVE_MS: number = 28800;

@Component
export struct CelestialPowerOrb {
  @Prop @Watch('onConnectionChanged') isConnected: boolean = false;
  @Prop isConnecting: boolean = false;
  @Prop isStopping: boolean = false;
  @Prop ipText: string = '';
  @StorageLink('theme_revision') @Watch('redraw') themeRevision: number = 0;
  onToggle: () => void = () => {};

  @State private rotation: number = 0;
  private dial: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true));
  private arcs: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true));
  private dialReady: boolean = false;
  private arcsReady: boolean = false;
  private visible: boolean = false;

  private titleText(): string {
    if (this.isStopping) { return '正在断开'; }
    if (this.isConnecting) {
      return this.isConnected ? '正在断开' : '正在连接';
    }
    return this.isConnected ? '已连接' : '开启连接';
  }

  private accent(): ResourceColor {
    return this.isConnected ? $r('app.color.ui_success') : TunBoxColors.primaryFor(this.themeRevision);
  }

  private onConnectionChanged(): void {
    this.redraw();
    this.updateRotation();
  }

  private redraw(): void {
    if (this.dialReady) {
      const dark = ThemeService.isDark();
      this.dial.clearRect(0, 0, DIAL_SIZE, DIAL_SIZE);
      this.dial.lineCap = 'butt';
      for (let index = 0; index < 60; index++) {
        const angle = index * Math.PI / 30;
        const major = index % 5 === 0;
        const inner = TICK_RADIUS - (major ? 9 : 5);
        this.dial.strokeStyle = dark ? '#A69E8E' : '#766E60';
        this.dial.lineWidth = major ? 1.6 : 1;
        this.dial.beginPath();
        this.dial.moveTo(DIAL_CENTER + inner * Math.cos(angle), DIAL_CENTER + inner * Math.sin(angle));
        this.dial.lineTo(DIAL_CENTER + TICK_RADIUS * Math.cos(angle), DIAL_CENTER + TICK_RADIUS * Math.sin(angle));
        this.dial.stroke();
      }
      this.strokeArc(this.dial, TRACK_RADIUS, 6, dark ? '#3B3932' : '#E2DAD0', 0, 360);
      this.strokeArc(this.dial, 76, 1, dark ? '#605B4E' : '#B7A99B', 0, 360);
    }
    if (this.arcsReady) {
      const accent = this.isConnected ? (ThemeService.isDark() ? '#73DE8A' : '#258144')
        : ThemeService.semanticPalette(this.themeRevision).brandPrimary;
      this.arcs.clearRect(0, 0, DIAL_SIZE, DIAL_SIZE);
      this.arcs.lineCap = 'round';
      this.strokeArc(this.arcs, TRACK_RADIUS, 6, accent, OrbLayout.ARC1.startAt(0) + 45, OrbLayout.ARC1.sweepDeg + 22);
      this.strokeArc(this.arcs, TRACK_RADIUS, 6, accent, OrbLayout.ARC2.startAt(0) + 45, OrbLayout.ARC2.sweepDeg + 22);
    }
  }

  private strokeArc(ctx: CanvasRenderingContext2D, radius: number, width: number, color: string,
    start: number, sweep: number): void {
    ctx.strokeStyle = color;
    ctx.lineWidth = width;
    ctx.beginPath();
    ctx.arc(DIAL_CENTER, DIAL_CENTER, radius, start * Math.PI / 180, (start + sweep) * Math.PI / 180);
    ctx.stroke();
  }

  @StorageLink('reduce_motion') @Watch('onMotionChanged') private reduceMotion: boolean = false;

  private onMotionChanged(): void { this.updateRotation(); }

  private updateRotation(): void {
    const from = this.rotation % 360;
    if (this.reduceMotion || !this.visible || !this.arcsReady) {
      this.getUIContext().animateTo({ duration: 0 }, () => { this.rotation = from; });
      return;
    }
    this.rotation = from;
    this.getUIContext().animateTo({
      duration: this.isConnected ? ROTATION_ACTIVE_MS : ROTATION_IDLE_MS,
      curve: Curve.Linear,
      iterations: -1
    }, () => { this.rotation = from + 360; });
  }

  private haptic(): void {
    try {
      const effect: vibrator.VibrateTime = { type: 'time', duration: 18 };
      const attr: vibrator.VibrateAttribute = { usage: 'touch' };
      vibrator.startVibration(effect, attr).catch((): void => {});
    } catch (err) {
      // 设备不支持震动时继续处理点击。
    }
  }

  build() {
    Button({ type: ButtonType.Normal }) {
      Stack({ alignContent: Alignment.Center }) {
        Canvas(this.dial)
          .width(DIAL_SIZE).height(DIAL_SIZE)
          .onReady(() => {
            this.dialReady = true;
            this.redraw();
          })
        Canvas(this.arcs)
          .width(DIAL_SIZE).height(DIAL_SIZE)
          .rotate({ angle: this.rotation })
          .onReady(() => {
            this.arcsReady = true;
            this.redraw();
            this.updateRotation();
          })
        Column({ space: 6 }) {
          if (this.isConnecting || this.isStopping) {
            LoadingProgress()
              .width(36).height(36)
              .color(this.accent())
          } else {
            Image($r('app.media.ic_power'))
              .width(36).height(36)
              .fillColor(this.accent())
          }
          Text(this.titleText())
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.isConnected ? this.accent() : TunBoxColors.textPrimaryFor(this.themeRevision))
        }
        if (this.isConnected && this.ipText.length > 0) {
          Text(this.ipText)
            .width(130)
            .fontSize(this.ipText.length > 24 ? 9 : 11)
            .fontFamily('monospace')
            .fontColor(TunBoxColors.textSecondaryFor(this.themeRevision))
            .textAlign(TextAlign.Center)
            .wordBreak(WordBreak.BREAK_ALL)
            .maxLines(2)
            .offset({ y: 49 })
        }
      }
      .width(DIAL_SIZE).height(DIAL_SIZE)
    }
    .width(DIAL_SIZE).height(DIAL_SIZE)
    .padding(0)
    .borderRadius(DIAL_CENTER)
    .backgroundColor(Color.Transparent)
    .stateEffect(false)
    .accessibilityText(this.isConnecting || this.isStopping ? this.titleText()
      : this.isConnected ? '已连接，点击断开连接' : '开启连接')
    .clickEffect(TunBoxMotion.pressControl())
    .onVisibleAreaChange([0.05], (isVisible: boolean) => {
      this.visible = isVisible;
      this.updateRotation();
    })
    .onClick(() => {
      this.haptic();
      this.onToggle();
    })
  }
}

import { TunBoxColors, TunBoxMotion } from '../theme/TunBoxTokens';
import { TunBoxTextColors } from '../theme/TextColors';

@Component
export struct ProxyChainStatusBadge {
  @Prop active: boolean = false;
  @Prop pending: boolean = false;
  @StorageLink('theme_revision') themeRevision: number = 0;

  build() {
    Row({ space: 5 }) {
      Stack({ alignContent: Alignment.Center }) {
        if (this.pending) {
          LoadingProgress().width(10).height(10).color(TunBoxColors.primaryFor(this.themeRevision))
        } else {
          Circle({ width: 6, height: 6 })
            .fill(this.active ? TunBoxColors.success : TunBoxTextColors.secondaryFor(this.themeRevision))
            .animation(TunBoxMotion.stateChange())
        }
      }.width(10).height(10)
      Text(this.pending ? '切换中' : this.active ? '启用中' : '未启用')
        .fontSize(11).fontWeight(FontWeight.Medium)
        .fontColor(this.pending ? TunBoxColors.primaryFor(this.themeRevision)
          : this.active ? TunBoxColors.success : TunBoxTextColors.secondaryFor(this.themeRevision))
        .animation(TunBoxMotion.stateChange())
    }.height(24).justifyContent(FlexAlign.Center).padding({ left: 8, right: 8 })
      .borderRadius(12)
      .backgroundColor(this.pending ? TunBoxColors.primaryLightFor(this.themeRevision)
        : this.active ? TunBoxColors.successTint : TunBoxColors.surfaceSubtle(this.themeRevision))
      .animation(TunBoxMotion.stateChange())
      .flexShrink(0)
  }
}

import { TunBoxColors, TunBoxGeometry, TunBoxMotion } from '../theme/TunBoxTokens';

interface DockTab {
  id: number;
  title: string;
  icon: Resource;
}

@Component
export struct FloatingBottomBar {
  @StorageLink('theme_revision') themeRevision: number = 0;
  @Link currentTab: number;
  onSelect?: (index: number) => void = undefined;

  private tabs: DockTab[] = [
    { id: 0, title: '主页', icon: $r('app.media.ic_dashboard') },
    { id: 1, title: '节点', icon: $r('app.media.ic_nodes') },
    { id: 2, title: '数据', icon: $r('app.media.ic_chart') },
    { id: 3, title: '设置', icon: $r('app.media.ic_settings') }
  ];

  private select(index: number): void {
    if (this.onSelect !== undefined) {
      this.onSelect(index);
    } else {
      this.currentTab = index;
    }
  }

  build() {
    Row() {
      ForEach(this.tabs, (item: DockTab) => {
        Button({ type: ButtonType.Normal }) {
          Stack({ alignContent: Alignment.Top }) {
            Column()
              .width(30).height(3)
              .borderRadius(2)
              .backgroundColor(TunBoxColors.primaryFor(this.themeRevision))
              .opacity(this.currentTab === item.id ? 1 : 0)
              .animation(TunBoxMotion.stateChange())
            Column({ space: 3 }) {
              Image(item.icon)
                .width(22).height(22)
                .fillColor(this.currentTab === item.id ? TunBoxColors.primaryFor(this.themeRevision)
                  : TunBoxColors.textSecondaryFor(this.themeRevision))
              Text(item.title)
                .fontSize(12)
                .fontWeight(this.currentTab === item.id ? FontWeight.Bold : FontWeight.Medium)
                .fontColor(this.currentTab === item.id ? TunBoxColors.primaryFor(this.themeRevision)
                  : TunBoxColors.textSecondaryFor(this.themeRevision))
                .maxLines(1)
            }
            .width('100%').height('100%')
            .justifyContent(FlexAlign.Center)
          }
          .width('100%').height('100%')
        }
        .layoutWeight(1)
        .height('100%')
        .padding(0)
        .backgroundColor(Color.Transparent)
        .accessibilityText(this.currentTab === item.id ? item.title + '，已选中' : item.title)
        .clickEffect(TunBoxMotion.pressControl())
        .onClick(() => { this.select(item.id); })
      }, (item: DockTab) => `${item.id}`)
    }
    .width('94%')
    .height(TunBoxGeometry.dockHeight)
    .borderRadius(TunBoxGeometry.dockRadius)
    .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
    .border({ width: 1, color: TunBoxColors.cardBorder(this.themeRevision) })
    .margin({ bottom: TunBoxGeometry.dockBottomMargin() })
    .translate({ y: TunBoxGeometry.dockSink() })
  }
}

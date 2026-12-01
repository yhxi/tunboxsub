import { bundleManager } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { promptAction } from '@kit.ArkUI';
import { TunBoxColors } from '../theme/TunBoxTokens';
import { TunBoxTextColors } from '../theme/TextColors';

class LauncherIconOption {
  readonly name: string;
  readonly label: string;
  readonly icon: Resource;

  constructor(name: string, label: string, icon: Resource) {
    this.name = name;
    this.label = label;
    this.icon = icon;
  }
}

const ICONS: LauncherIconOption[] = [
  new LauncherIconOption('orbit', '轨道互联', $r('app.media.tunbox_icon_orbit')),
  new LauncherIconOption('relay', '双向接力', $r('app.media.tunbox_icon_relay')),
  new LauncherIconOption('constellation', '节点星座', $r('app.media.tunbox_icon_constellation')),
  new LauncherIconOption('signal', '信号波纹', $r('app.media.tunbox_icon_signal')),
  new LauncherIconOption('junction', '路由交汇', $r('app.media.tunbox_icon_junction')),
  new LauncherIconOption('weave', '数据织网', $r('app.media.tunbox_icon_weave'))
];

@Component
export struct LauncherIconPicker {
  @Prop themeRevision: number = 0;
  @State expanded: boolean = false;
  @State busy: boolean = false;
  @State ready: boolean = false;
  @State currentIcon: string = '';
  @State systemMessage: string = '';

  private async togglePicker(): Promise<void> {
    this.expanded = !this.expanded;
    if (!this.expanded) { return; }
    this.ready = false;
    this.systemMessage = '';
    if (typeof bundleManager.getAlternateIcons !== 'function' || typeof bundleManager.setAlternateIcon !== 'function') {
      this.systemMessage = '更换桌面图标需要支持 API 26.0.0 的 HarmonyOS。';
      return;
    }
    this.busy = true;
    try {
      const icons = await bundleManager.getAlternateIcons();
      if (!ICONS.every((option: LauncherIconOption): boolean =>
        icons.some((entry: bundleManager.AlternateIconInfo): boolean => entry.iconName === option.name))) {
        this.systemMessage = '系统未识别此安装包的备用图标。';
        return;
      }
      this.currentIcon = icons.find((entry: bundleManager.AlternateIconInfo): boolean => entry.enabled)?.iconName ?? '';
      this.ready = true;
    } catch (error) {
      this.systemMessage = '无法读取桌面图标，收起后重新打开可重试。';
    } finally {
      this.busy = false;
    }
  }

  private async selectIcon(name: string): Promise<void> {
    if (!this.ready || this.busy || name === this.currentIcon) { return; }
    this.busy = true;
    try {
      await bundleManager.setAlternateIcon(name);
      this.currentIcon = name;
      promptAction.showToast({ message: name.length === 0 ? '已恢复默认图标' : '已更换桌面图标' });
    } catch (error) {
      const code = (error as BusinessError).code;
      if (code === 17700309 && name.length === 0) {
        this.currentIcon = '';
        return;
      }
      promptAction.showToast({ message: code === 17700310
        ? '系统未能更换图标，使用自定义主题时可切换到官方主题后重试' : '更换图标失败，请重试' });
    } finally {
      this.busy = false;
    }
  }

  @Builder
  IconChoice(option: LauncherIconOption) {
    Button({ type: ButtonType.Normal }) {
      Column({ space: 6 }) {
        Image(option.icon)
          .width(44).height(44).borderRadius(11).objectFit(ImageFit.Contain)
        Text(option.label)
          .fontSize(12).fontWeight(this.currentIcon === option.name && this.ready ? FontWeight.Bold : FontWeight.Medium)
          .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }
    }
    .width('100%').height(83).padding(4)
    .borderRadius(12)
    .border({
      width: 1,
      color: this.currentIcon === option.name && this.ready
        ? TunBoxColors.primaryFor(this.themeRevision) : TunBoxColors.cardBorder(this.themeRevision)
    })
    .backgroundColor(this.currentIcon === option.name && this.ready
      ? TunBoxColors.primaryLightFor(this.themeRevision) : TunBoxColors.surfaceCard(this.themeRevision))
    .enabled(this.ready && !this.busy)
    .accessibilityText(this.currentIcon === option.name && this.ready ? option.label + '，已选中' : option.label)
    .onClick((): void => { this.selectIcon(option.name); })
  }

  build() {
    Column({ space: 8 }) {
      Button({ type: ButtonType.Normal }) {
        Row({ space: 8 }) {
          Text('应用图标')
            .fontSize(14).fontColor(TunBoxTextColors.primaryFor(this.themeRevision)).layoutWeight(1)
          Text(this.expanded ? '收起' : '更换')
            .fontSize(12).fontColor(TunBoxColors.primaryFor(this.themeRevision))
          Image($r('app.media.ic_arrow_right')).width(14).height(14)
            .fillColor(TunBoxColors.textMutedFor(this.themeRevision))
            .rotate({ angle: this.expanded ? 90 : 0 })
        }.width('100%')
      }
      .width('100%').height(44).padding(0)
      .backgroundColor(Color.Transparent)
      .enabled(!this.busy)
      .onClick((): void => { this.togglePicker(); })

      if (this.expanded) {
        if (this.systemMessage.length > 0) {
          Text(this.systemMessage).fontSize(11).width('100%')
            .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        } else if (this.busy) {
          Text(this.ready ? '正在更换桌面图标…' : '正在读取桌面图标…').fontSize(11).width('100%')
            .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        }
        Grid() {
          ForEach(ICONS, (option: LauncherIconOption) => {
            GridItem() { this.IconChoice(option) }
          }, (option: LauncherIconOption): string => option.name)
        }
        .columnsTemplate('1fr 1fr 1fr').rowsTemplate('1fr 1fr')
        .columnsGap(7).rowsGap(7).width('100%').height(173)
        Button(this.ready && this.currentIcon.length === 0 ? '正在使用默认图标' : '恢复默认图标')
          .width('100%').height(38).fontSize(12)
          .fontColor(TunBoxColors.primaryFor(this.themeRevision))
          .backgroundColor(TunBoxColors.primaryLightFor(this.themeRevision))
          .enabled(this.ready && !this.busy && this.currentIcon.length > 0)
          .onClick((): void => { this.selectIcon(''); })
      }
    }.width('100%')
  }
}

import { TunBoxColors, TunBoxGeometry } from '../theme/TunBoxTokens';
import { TunBoxTextColors } from '../theme/TextColors';

@CustomDialog
export struct ManualBackupDialog {
  controller?: CustomDialogController;
  primary: string = '';
  choices: string[] = [];
  saved: string = '';
  onSave: (name: string) => void = () => {};
  @State private selected: string = '';
  @StorageLink('theme_revision') private themeRevision: number = 0;

  aboutToAppear(): void { this.selected = this.choices.includes(this.saved) ? this.saved : ''; }

  private save(name: string): void {
    this.controller?.close();
    this.onSave(name);
  }

  build() {
    Column({ space: 12 }) {
      Text('主备节点').fontSize(18).fontWeight(FontWeight.Bold)
        .fontColor(TunBoxTextColors.primaryFor(this.themeRevision)).width('100%')
      Text('主节点 ' + this.primary).fontSize(14).width('100%')
        .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
      Text('主节点无法连通、且备用节点通过验证时自动切换。可从首页手动切回主节点。')
        .fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      if (this.choices.length > 0) {
        Text('选择备用节点（' + this.choices.length + ' 个）').width('100%').fontSize(12)
          .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        List({ space: 4 }) {
          ForEach(this.choices, (name: string): void => {
            ListItem() {
              Button(name, { type: ButtonType.Normal })
                .width('100%').height(40).fontSize(13).borderRadius(8)
                .fontColor(this.selected === name ? TunBoxColors.primaryFor(this.themeRevision)
                  : TunBoxTextColors.primaryFor(this.themeRevision))
                .backgroundColor(this.selected === name ? TunBoxColors.primaryLightFor(this.themeRevision)
                  : Color.Transparent)
                .accessibilityText(this.selected === name ? name + '，已选中' : name)
                .onClick((): void => { this.selected = name; })
            }
          }, (name: string): string => name)
        }.width('100%').constraintSize({ maxHeight: 230 })
      } else {
        Text('当前订阅没有可用的备用节点').width('100%').fontSize(12)
          .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      }
      Button('保存备用节点').width('100%').enabled(this.selected.length > 0)
        .onClick((): void => this.save(this.selected))
      Row({ space: 8 }) {
        Button('取消').layoutWeight(1).onClick((): void => { this.controller?.close(); })
        if (this.saved.length > 0) {
          Button('关闭主备').layoutWeight(1).onClick((): void => this.save(''))
        }
      }.width('100%')
    }.width('100%').padding(20).borderRadius(TunBoxGeometry.cardRadius)
      .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
  }
}

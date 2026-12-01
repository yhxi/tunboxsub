const routeCardStorage = new LocalStorage();

@Entry(routeCardStorage)
@Component
struct RouteCard {
  @LocalStorageProp('routeFormId') formId: string = '';
  @LocalStorageProp('routeTitle') title: string = '';
  @LocalStorageProp('routeState') state: string = '未连接';
  @LocalStorageProp('routeNode') node: string = '';
  @LocalStorageProp('routeAction') action: string = '绑定订阅';
  @LocalStorageProp('routeBusy') busy: boolean = false;

  private edit(): void {
    postCardAction(this, { 'action': 'message', 'params': { 'command': 'edit_card' } });
  }

  private activate(): void {
    if (this.title.length === 0) { this.edit(); return; }
    postCardAction(this, {
      'action': 'router',
      'abilityName': 'EntryAbility',
      'params': { 'targetPage': 'pages/HomePage', 'routeFormId': this.formId }
    });
  }

  build() {
    Column({ space: 6 }) {
      Row({ space: 6 }) {
        Text(this.title || '快捷线路').fontSize(15).fontWeight(FontWeight.Bold).layoutWeight(1)
          .fontColor($r('app.color.form_text_primary')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Button('编辑', { type: ButtonType.Normal }).fontSize(11).height(32)
          .backgroundColor($r('app.color.form_panel_background')).fontColor($r('app.color.form_text_secondary'))
          .accessibilityText('编辑卡片绑定的订阅').onClick((): void => { this.edit(); })
      }.width('100%')
      Text(this.node.length > 0 ? '当前 · ' + this.node : this.state)
        .fontSize(12).fontColor($r('app.color.form_text_secondary')).width('100%')
        .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      Blank()
      Button(this.action).height(36).fontSize(12).width('100%')
        .enabled(!this.busy && this.action !== '已使用此线路')
        .onClick((): void => { this.activate(); })
    }.width('100%').height('100%').padding(12).alignItems(HorizontalAlign.Start)
  }
}

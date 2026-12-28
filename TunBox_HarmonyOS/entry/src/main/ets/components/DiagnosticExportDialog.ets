import { DiagnosticDateRange } from '../commons/services/DiagnosticDateRange';
import { TunBoxColors, TunBoxGeometry } from '../theme/TunBoxTokens';
import { TunBoxTextColors } from '../theme/TextColors';

@CustomDialog
export struct DiagnosticExportDialog {
  controller?: CustomDialogController;
  onExport: (range: DiagnosticDateRange | null) => void = () => {};
  @StorageLink('theme_revision') private themeRevision: number = 0;
  @State private startDate: Date = new Date();
  @State private endDate: Date = new Date();

  private selectDate(start: boolean): void {
    this.getUIContext().showDatePickerDialog({
      end: new Date(),
      selected: start ? this.startDate : this.endDate,
      onDateAccept: (date: Date): void => {
        if (start) { this.startDate = date; } else { this.endDate = date; }
      }
    });
  }

  private exportRange(range: DiagnosticDateRange | null): void {
    this.controller?.close();
    this.onExport(range);
  }

  build() {
    Column({ space: 12 }) {
      Text('导出诊断日志').fontSize(18).fontWeight(FontWeight.Bold).width('100%')
        .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
      Text('按手机本地日期筛选，包含开始日和结束日。')
        .width('100%').fontSize(12).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      Button('开始日期 ' + DiagnosticDateRange.dateLabel(this.startDate)).width('100%')
        .onClick((): void => this.selectDate(true))
      Button('结束日期 ' + DiagnosticDateRange.dateLabel(this.endDate)).width('100%')
        .onClick((): void => this.selectDate(false))
      if (!new DiagnosticDateRange(this.startDate, this.endDate).valid()) {
        Text('结束日期不能早于开始日期').width('100%').fontSize(12).fontColor(TunBoxColors.danger)
      }
      Button('导出所选日期').width('100%')
        .enabled(new DiagnosticDateRange(this.startDate, this.endDate).valid())
        .onClick((): void => this.exportRange(new DiagnosticDateRange(this.startDate, this.endDate)))
      Row({ space: 8 }) {
        Button('取消').layoutWeight(1).onClick((): void => { this.controller?.close(); })
        Button('导出全部').layoutWeight(1).onClick((): void => this.exportRange(null))
      }.width('100%')
    }.width('100%').padding(20).borderRadius(TunBoxGeometry.cardRadius)
      .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
  }
}

import { promptAction } from '@kit.ArkUI';
import { ConnectionTimeline, ConnectionTimelineEntry } from '../commons/services/ConnectionTimeline';
import { DiagnosticDateRange } from '../commons/services/DiagnosticDateRange';
import { DiagnosticExportService } from '../commons/services/DiagnosticExportService';
import { TunBoxColors, TunBoxGeometry } from '../theme/TunBoxTokens';
import { TunBoxTextColors } from '../theme/TextColors';

const EXPORT_RADIUS_MS = 3 * 60 * 1000;

@CustomDialog
export struct ConnectionTimelineDialog {
  controller?: CustomDialogController;
  state: string = '';
  @StorageLink('theme_revision') private themeRevision: number = 0;
  @State private entries: ConnectionTimelineEntry[] = [];
  @State private loading: boolean = true;
  @State private exporting: boolean = false;
  private active: boolean = true;

  aboutToAppear(): void {
    const context = getContext(this) as Context;
    ConnectionTimeline.load(context).then((entries: ConnectionTimelineEntry[]): void => {
      if (this.active) { this.entries = entries; }
    }).catch((): void => {}).finally((): void => { if (this.active) { this.loading = false; } });
  }

  aboutToDisappear(): void { this.active = false; }

  private async exportNear(entry: ConnectionTimelineEntry): Promise<void> {
    if (this.exporting) { return; }
    this.exporting = true;
    try {
      const context = getContext(this) as Context;
      const count = await DiagnosticExportService.save(context, this.state, DiagnosticDateRange.around(entry.at, EXPORT_RADIUS_MS));
      if (count >= 0) {
        promptAction.showToast({ message: count > 0 ? '已导出事件前后 3 分钟的日志' : '这段时间没有保留的日志' });
      }
    } catch (_error) {
      promptAction.showToast({ message: '导出失败，请重试' });
    } finally {
      if (this.active) { this.exporting = false; }
    }
  }

  build() {
    Column({ space: 12 }) {
      Text('故障时间线').fontSize(18).fontWeight(FontWeight.Bold).width('100%')
        .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
      if (this.loading || this.entries.length === 0) {
        Text(this.loading ? '正在读取诊断事件…' : '暂无保留的连接事件').width('100%').fontSize(13)
          .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      } else {
        Text('点「导出」可保存事件前后 3 分钟的脱敏日志。').width('100%').fontSize(12)
          .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        List({ space: 8 }) {
          ForEach(this.entries, (entry: ConnectionTimelineEntry): void => {
            ListItem() {
              Row({ space: 8 }) {
                Column({ space: 4 }) {
                  Text(entry.label).fontSize(14).width('100%')
                    .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
                  Text(new Date(entry.at).toLocaleString()).fontSize(12).width('100%')
                    .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
                }.layoutWeight(1)
                Button('导出').fontSize(12).height(34).enabled(!this.exporting)
                  .onClick((): void => { this.exportNear(entry); })
              }.width('100%')
            }
          }, (entry: ConnectionTimelineEntry): string => entry.at + ':' + entry.label)
        }.width('100%').constraintSize({ maxHeight: 370 })
      }
      Button('关闭').width('100%').onClick((): void => { this.controller?.close(); })
    }.width('100%').padding(20).borderRadius(TunBoxGeometry.cardRadius)
      .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
  }
}

import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { UpdateAsset } from '../commons/services/UpdateChecker';
import { UpdateDownloadCancellation, UpdateDownloader } from '../commons/services/UpdateDownloader';
import { TunBoxColors, TunBoxGeometry } from '../theme/TunBoxTokens';
import { TunBoxTextColors } from '../theme/TextColors';

@CustomDialog
export struct UpdateDialog {
  controller?: CustomDialogController;
  asset: UpdateAsset = new UpdateAsset();
  @StorageLink('theme_revision') themeRevision: number = 0;
  @State busy: boolean = false;
  @State checking: boolean = true;
  @State progress: number = -1;
  @State path: string = '';
  @State status: string = '';
  private active: boolean = true;
  private cancellation: UpdateDownloadCancellation | null = null;

  aboutToAppear(): void {
    const context = getContext(this) as common.UIAbilityContext;
    UpdateDownloader.findVerified(context, this.asset).then((path: string): void => {
      if (this.active && path.length > 0) {
        this.path = path;
        this.progress = 100;
        this.status = '已找到并校验之前下载的 HAP。';
      }
    }).catch((): void => { /* A local cache error still allows a fresh download. */ })
      .finally((): void => { if (this.active) { this.checking = false; } });
  }

  aboutToDisappear(): void {
    this.active = false;
    this.cancellation?.cancel();
  }

  private async runAction(): Promise<void> {
    if (this.busy || this.checking) { return; }
    const context = getContext(this) as common.UIAbilityContext;
    this.busy = true;
    try {
      if (this.path.length === 0) {
        this.cancellation = new UpdateDownloadCancellation();
        this.progress = 0;
        this.status = '正在从 GitHub 下载…';
        const path = await UpdateDownloader.download(context, this.asset, (received: number, total: number): void => {
          const percent = Math.min(99, Math.floor(received * 100 / total));
          if (this.active && this.progress !== percent) { this.progress = percent; }
        }, this.cancellation);
        if (!this.active) { return; }
        this.path = path;
        this.progress = 100;
        this.status = '下载完成，已校验 HAP。';
      } else if (!fs.accessSync(this.path)) {
        this.path = '';
        this.progress = -1;
        this.status = '文件已被清理，请重新下载。';
      } else {
        await UpdateDownloader.open(context, this.path);
        this.status = '已交给系统打开。';
      }
    } catch (error) {
      this.status = (error as Error).message;
      if (this.path.length === 0) { this.progress = -1; }
    } finally {
      this.cancellation = null;
      this.busy = false;
    }
  }

  build() {
    Column({ space: 14 }) {
      Text(`发现新版本 v${this.asset.version}`).fontSize(19).fontWeight(FontWeight.Bold)
        .fontColor(TunBoxTextColors.primaryFor(this.themeRevision)).width('100%')
      if (this.asset.notes.length > 0) {
        Scroll() {
          Text(this.asset.notes).fontSize(14).width('100%')
            .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        }.width('100%').constraintSize({ maxHeight: 190 })
      }
      Text(`${(this.asset.size / 1024 / 1024).toFixed(1)} MB · 未签名 HAP，签名后可安装`)
        .fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      if (this.progress >= 0) {
        Row({ space: 10 }) {
          Progress({ value: this.progress, total: 100, type: ProgressType.Linear })
            .layoutWeight(1).color(TunBoxColors.primaryFor(this.themeRevision))
            .accessibilityDescription(`安装包下载进度 ${this.progress}%`)
          Text(`${this.progress}%`).fontSize(12).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        }.width('100%')
      }
      if (this.status.length > 0) {
        Text(this.status).width('100%').fontSize(12)
          .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      }
      Row({ space: 10 }) {
        Button(this.busy && this.path.length === 0 ? '取消下载' : this.path.length === 0 ? '稍后' : '关闭')
          .layoutWeight(1).enabled(!this.busy || this.path.length === 0)
          .onClick((): void => {
            if (this.busy) { this.cancellation?.cancel(); } else { this.controller?.close(); }
          })
        Button(this.checking ? '检查本地包…' : this.busy ? '处理中…' : this.path.length === 0 ? '下载' : '打开')
          .layoutWeight(1).enabled(!this.busy && !this.checking)
          .backgroundColor(TunBoxColors.primaryFor(this.themeRevision)).fontColor(TunBoxColors.textOnPrimaryFor(this.themeRevision))
          .onClick((): void => { this.runAction(); })
      }.width('100%')
    }
    .width('100%').padding(20)
    .borderRadius(TunBoxGeometry.cardRadius)
    .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
  }
}

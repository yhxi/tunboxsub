/**
 * BackupPage —— 备份与恢复（2026-10-27 从主页右上角「备份」迁出）
 *
 * 导出订阅、节点、规则和设置，完整备份使用 AES-256-GCM 加密。
 * 系统文件选择器导入、加密备份密码重试（最多 3 次）、恢复后重载设置。
 * 入口在「设置 → 关于 → 备份与恢复」。
 */
import { promptAction , LengthMetrics} from '@kit.ArkUI';
import { picker, fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { TunBoxColors, TunBoxGeometry, TunBoxMotion } from '../theme/TunBoxTokens';
import { TopNavBar } from '../components/TopNavBar';
import { SettingsService } from '../commons/services/SettingsService';
import { AppSettings } from '../commons/models/AppSettings';
import { BackupRestoreService, RestoreOutcome } from '../commons/services/BackupRestoreService';
import { BackupCrypto } from '../commons/services/BackupCrypto';
import { ImportFilePolicy } from '../commons/services/ImportFilePolicy';
import { AppLogger } from '../commons/utils/AppLogger';

const TAG = 'BackupPage';

/**
 * 备份密码输入弹窗：导出/导入加密备份时收集密码。
 * mode: 'export'（设置密码）| 'import'（输入备份密码）
 */
@CustomDialog
struct BackupPasswordDialog {
  controller?: CustomDialogController;
  /** 仅供配色 token 登记重绘依赖（2026-10-28 真机取证：themeRevision 必须在 build 表达式里被读到） */
  @StorageLink('theme_revision') themeRevision: number = 0;
  @State mode: string = 'export';
  @State attemptHint: string = '';
  @State password: string = '';
  onSubmit: (password: string) => void = (_password: string) => {};
  onCancel: () => void = () => {};

  build() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Image($r('app.media.ic_lock')).width(18).height(18).fillColor(TunBoxColors.primaryFor(this.themeRevision))
        Text(this.mode === 'export' ? '设置备份密码' : '输入备份密码')
          .fontSize(16).fontWeight(FontWeight.Bold).fontColor(TunBoxColors.textPrimaryFor(this.themeRevision)).layoutWeight(1)
      }.width('100%')
      if (this.mode === 'export') {
        Text(this.attemptHint.length > 0 ? this.attemptHint : '完整备份含订阅凭据与节点配置。密码至少 8 个字符，遗忘后无法恢复。')
          .fontSize(11.5).fontColor(TunBoxColors.textMutedFor(this.themeRevision)).width('100%')
      } else {
        Text(this.attemptHint.length > 0 ? this.attemptHint : '此备份已加密，请输入导出时设置的密码。')
          .fontSize(11.5).fontColor(TunBoxColors.textMutedFor(this.themeRevision)).width('100%')
      }
      TextInput({ placeholder: '备份密码', text: this.password })
        .type(InputType.Password)
        .width('100%').height(42).borderRadius(8)
        .fontSize(13)
        .onChange((value: string) => {
          this.password = value;
        })
      Row({ space: 10 }) {
        Button('取消')
          .layoutWeight(1).height(38).borderRadius(8)
          .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision)).fontColor(TunBoxColors.textMutedFor(this.themeRevision)).fontSize(13)
          .borderWidth(1).borderColor(TunBoxColors.cardBorder(this.themeRevision))
          .onClick(() => {
            if (this.controller !== undefined) {
              this.controller.close();
            }
            this.onCancel();
          })
        Button(this.mode === 'export' ? '确认导出' : '解密恢复')
          .layoutWeight(1).height(38).borderRadius(8)
          .backgroundColor(TunBoxColors.primaryFor(this.themeRevision)).fontColor(TunBoxColors.textOnPrimaryFor(this.themeRevision)).fontSize(13)
          .onClick(() => {
            const minimum = this.mode === 'export' ? 8 : 4;
            if (this.password.length < minimum) {
              this.attemptHint = `密码至少 ${minimum} 个字符，请重新输入。`;
              return;
            }
            const pw = this.password;
            if (this.controller !== undefined) {
              this.controller.close();
            }
            this.onSubmit(pw);
          })
      }.width('100%')
    }
    .padding(20)
    .borderRadius(20)
    // 沉浸光感：材质由系统托管，根容器不设不透明底色/模糊/自定义阴影。
  }
}

@Entry
@Component
struct BackupPage {
  @StorageLink('theme_revision') themeRevision: number = 0;
  @State toastMsg: string = '';
  @State private importing: boolean = false;
  @State private hasRecovery: boolean = false;
  private settings: AppSettings = new AppSettings();
  private exportPassword: string = '';
  private exportPending: boolean = false;
  private importPendingText: string = '';
  private importAttempt: number = 0;
  @State private importDialogMode: string = 'import';
  @State private importHint: string = '';
  private backupPasswordDialog: CustomDialogController = new CustomDialogController({
    builder: BackupPasswordDialog({
      mode: this.importDialogMode,
      attemptHint: this.importHint,
      onSubmit: (password: string): void => {
        if (this.exportPending) {
          this.exportPending = false;
          this.exportPassword = password;
          this.doExport();
        } else if (this.importPendingText.length > 0) {
          this.decryptImportedBackup(this.importPendingText, password);
        }
      },
      onCancel: (): void => {
        this.exportPending = false;
        this.exportPassword = '';
        this.importPendingText = '';
      }
    }),
    autoCancel: true
  });

  aboutToAppear(): void {
    this.bootstrap();
  }

  private async bootstrap(): Promise<void> {
    const ctx = getContext(this) as Context;
    await SettingsService.init(ctx);
    this.settings = await SettingsService.load();
    this.hasRecovery = BackupRestoreService.hasRecoverySnapshot(ctx);
  }

  private async onExportClick(): Promise<void> {
    // 打开密码弹窗前先取盘上最新设置，避免页面刚创建时导出到默认值。
    this.settings = await SettingsService.load();
    this.exportPending = true;
    this.importDialogMode = 'export';
    this.importHint = '';
    this.exportPassword = '';
    this.backupPasswordDialog.open();
  }

  /** 加密并检查大小后，再打开系统文件选择器。 */
  private async doExport(): Promise<void> {
    try {
      const password = this.exportPassword;
      this.exportPassword = '';
      if (password.length < 8) { return; }
      const json = await BackupRestoreService.exportJsonWithSettings(this.settings);
      const enc = BackupCrypto.encrypt(json, password);
      if (!enc.ok) {
        promptAction.showToast({ message: enc.message });
        return;
      }
      const bytes = new util.TextEncoder().encodeInto(enc.text);
      const sizeError = ImportFilePolicy.validateSize(bytes.byteLength, ImportFilePolicy.BACKUP_JSON_MAX_BYTES, '备份文件');
      if (sizeError.length > 0) {
        promptAction.showToast({ message: sizeError });
        return;
      }
      const docPicker = new picker.DocumentViewPicker(getContext(this) as Context);
      const opts = new picker.DocumentSaveOptions();
      opts.newFileNames = [BackupRestoreService.defaultFileName()];
      opts.fileSuffixChoices = ['JSON 备份|.json'];
      const uris = await docPicker.save(opts);
      if (uris.length === 0) {
        return;
      }
      const f = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        if (fs.writeSync(f.fd, bytes.buffer) !== bytes.byteLength) { throw new Error('备份文件写入不完整'); }
      } finally {
        fs.closeSync(f);
      }
      const slash = uris[0].lastIndexOf('/');
      const savedName = slash >= 0 ? uris[0].substring(slash + 1) : '备份文件';
      this.toastMsg = '✓ 备份文件已成功导出！';
      promptAction.showToast({ message: `备份已导出：${savedName}` });
      AppLogger.info(TAG, `backup exported: ${uris[0]}`);
    } catch (e) {
      this.toastMsg = '';
      promptAction.showToast({ message: '导出备份失败，请重试' });
      AppLogger.error(TAG, `backup export failed: ${AppLogger.errText(e)}`);
    }
  }

  /** 导入：系统文件选择器挑 .json → 加密则先要密码 → 校验恢复 */
  private async onImportClick(): Promise<void> {
    if (this.importing) { return; }
    this.importing = true;
    try {
      const docPicker = new picker.DocumentViewPicker(getContext(this) as Context);
      const opts = new picker.DocumentSelectOptions();
      opts.maxSelectNumber = 1;
      opts.fileSuffixFilters = ['.json'];
      const uris = await docPicker.select(opts);
      if (uris.length === 0) {
        return;
      }
      const uri = uris[0];
      const file = fs.openSync(uri, fs.OpenMode.READ_ONLY);
      let text = '';
      try {
        const stat = fs.statSync(file.fd);
        // 上限取自 ImportFilePolicy 单一来源。它同时是**内存护栏**：下面按
        // stat.size 全量分配 ArrayBuffer，随后还要整份 JSON.parse（解析后对象图
        // 的内存峰值是文本的数倍），无上限时用户误选大文件即 OOM/卡死主线程。
        const sizeError: string = ImportFilePolicy.validateSize(
          Number(stat.size), ImportFilePolicy.BACKUP_JSON_MAX_BYTES, '备份文件');
        if (sizeError.length > 0) {
          promptAction.showToast({ message: sizeError });
          AppLogger.warn(TAG, `backup import rejected: ${sizeError}`);
          return;
        }
        const buf = new ArrayBuffer(Number(stat.size));
        let readLen = 0;
        while (readLen < Number(stat.size)) {
          const chunk = fs.readSync(file.fd, buf, { offset: readLen, length: Number(stat.size) - readLen });
          if (chunk <= 0) {
            break;
          }
          readLen += chunk;
        }
        text = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf, 0, readLen));
      } finally {
        fs.closeSync(file);
      }
      if (BackupCrypto.isEncrypted(text)) {
        this.importAttempt = 0;
        this.openImportPasswordDialog(text, '');
        return;
      }
      await this.confirmImport(text);
    } catch (e) {
      AppLogger.warn(TAG, `backup import failed: ${AppLogger.errText(e)}`);
      promptAction.showToast({ message: '导入失败，请重试' });
    } finally {
      this.importing = false;
    }
  }

  /** 对导入文本尝试解密：成功→继续导入；失败→重开密码弹窗（最多 3 次） */
  private decryptImportedBackup(text: string, password: string): void {
    const dec = BackupCrypto.decrypt(text, password);
    if (dec.ok) {
      this.importPendingText = '';
      this.importAttempt = 0;
      this.finishImport(dec.text);
      return;
    }
    promptAction.showToast({ message: dec.message });
    this.importAttempt += 1;
    if (this.importAttempt >= 3) {
      this.importAttempt = 0;
      this.importPendingText = '';
      return;
    }
    this.openImportPasswordDialog(text, `密码错误，还可尝试 ${3 - this.importAttempt} 次。`);
  }

  private openImportPasswordDialog(text: string, hint: string): void {
    this.importPendingText = text;
    this.exportPending = false;
    this.importHint = hint;
    this.importDialogMode = 'import';
    this.backupPasswordDialog.open();
  }

  private async finishImport(text: string): Promise<void> {
    if (this.importing) { return; }
    this.importing = true;
    try { await this.confirmImport(text); }
    catch (_error) {
      promptAction.showToast({ message: '导入失败，请重试' });
    } finally { this.importing = false; }
  }

  private async confirmImport(text: string, allowMerge: boolean = true): Promise<void> {
    let message: string;
    try { message = BackupRestoreService.previewImport(text); }
    catch (error) {
      promptAction.showToast({ message: (error as Error).message || '备份格式不正确。' });
      return;
    }
    const merge = allowMerge && message.startsWith('只添加');
    const buttons: promptAction.Button[] = [{ text: '取消', color: $r('app.color.ui_text_secondary') },
      { text: '覆盖恢复', color: $r('app.color.ui_text_blue') }];
    if (merge) { buttons.push({ text: '只添加缺少的', color: $r('app.color.ui_text_blue') }); }
    const response = await promptAction.showDialog({
      title: '确认恢复备份',
      message,
      buttons
    });
    if (response.index === 1 || (merge && response.index === 2)) {
      try {
        const context = getContext(this) as Context;
        this.applyImportOutcome(await BackupRestoreService.importJsonText(text, context, response.index === 2));
        this.hasRecovery = BackupRestoreService.hasRecoverySnapshot(context);
      } finally { this.importPendingText = ''; }
    }
  }

  private async restoreRecoverySnapshot(): Promise<void> {
    if (this.importing) { return; }
    this.importing = true;
    try {
      await this.confirmImport(await BackupRestoreService.recoverySnapshot(getContext(this) as Context), false);
    } catch (_error) {
      promptAction.showToast({ message: '无法读取恢复前快照' });
    } finally { this.importing = false; }
  }

  /** 导入结果应用：恢复成功则重载设置/订阅并提示 */
  private applyImportOutcome(outcome: RestoreOutcome): void {
    if (!outcome.ok) {
      promptAction.showToast({ message: outcome.message });
      return;
    }
    this.toastMsg = outcome.message;
    promptAction.showToast({ message: outcome.message });
    SettingsService.load().then((loaded: AppSettings): void => {
      this.settings = loaded;
      AppStorage.setOrCreate('reduce_motion', loaded.reduceMotion);
      // 备份可能带走主题/订阅/节点，通知各页在下次展示时重载。
      AppStorage.setOrCreate('theme_revision', (AppStorage.get<number>('theme_revision') ?? 0) + 1);
      AppStorage.setOrCreate('subscription_revision',
        (AppStorage.get<number>('subscription_revision') ?? 0) + 1);
      AppStorage.setOrCreate('public_ip_revision',
        (AppStorage.get<number>('public_ip_revision') ?? 0) + 1);
    }).catch((): void => {});
  }

  @Builder
  BackupCard(title: string, desc: string, buttonLabel: string, primary: boolean, action: () => void) {
    Column({ space: 6 }) {
      Text(title).fontSize(13).fontWeight(FontWeight.Bold).fontColor(TunBoxColors.textPrimaryFor(this.themeRevision)).width('100%')
      Text(desc).fontSize(11).fontColor(TunBoxColors.textMutedFor(this.themeRevision)).width('100%')
      Button(buttonLabel)
        .enabled(!this.importing)
        .width('100%').borderRadius(8).fontSize(12.5)
        .backgroundColor(primary ? TunBoxColors.primaryFor(this.themeRevision) : TunBoxColors.surfaceCard(this.themeRevision))
        .fontColor(primary ? TunBoxColors.textOnPrimaryFor(this.themeRevision) : TunBoxColors.textPrimaryFor(this.themeRevision))
        .borderWidth(primary ? 0 : 1.5)
        .borderColor(TunBoxColors.cardBorder(this.themeRevision))
        .onClick(action)
    }
    .width('100%').padding(12).borderRadius(12)
    .backgroundColor(TunBoxColors.background(this.themeRevision))
    .borderWidth(1).borderColor(TunBoxColors.cardBorder(this.themeRevision))
  }

  /** 路由推入式子页统一转场：水平滑动 + 淡入淡出（与页签切换同规格，见 TunBoxMotion） */
  pageTransition() {
    PageTransitionEnter({ duration: TunBoxMotion.ms, curve: TunBoxMotion.curve })
      .translate({ x: TunBoxMotion.slidePercent, y: 0 }).opacity(0)
    PageTransitionExit({ duration: TunBoxMotion.ms, curve: TunBoxMotion.curve })
      .translate({ x: `-${TunBoxMotion.slidePercent}`, y: 0 }).opacity(0)
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column().width('100%').height('100%')
        .linearGradient({ angle: 180, colors: [[TunBoxColors.bgGradientStart(this.themeRevision), 0.0], [TunBoxColors.bgGradientEnd(this.themeRevision), 1.0]] })
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])

      Column() {
        TopNavBar({ title: '备份与恢复', hasBack: true })
        Scroll() {
          Column({ space: 14 }) {
            Column({ space: 8 }) {
              Row({ space: 8 }) {
                Image($r('app.media.ic_doc')).width(20).height(20).fillColor(TunBoxColors.primaryFor(this.themeRevision))
                Text('备份与恢复').fontSize(16).fontWeight(FontWeight.Bold)
                  .fontColor(TunBoxColors.textPrimaryFor(this.themeRevision)).layoutWeight(1)
              }.width('100%')
              Text('备份范围包括当前全部已导入的订阅、节点以及自定义规则配置。')
                .fontSize(12).fontColor(TunBoxColors.textMutedFor(this.themeRevision)).width('100%')
            }
            .width('100%').padding(TunBoxGeometry.cardPadding)
            .borderRadius(TunBoxGeometry.cardRadius)
            .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
            .border({ width: 1, color: TunBoxColors.cardBorder(this.themeRevision) })

            this.BackupCard('📤 导出当前配置备份',
              '生成包含所有订阅和规则的 .json 备份文件，便于多设备同步或留存。',
              '导出备份文件 (.json)', true, (): void => {
                this.onExportClick();
              })
            this.BackupCard('📥 导入恢复配置',
              '上传备份的 .json 配置文件，一键恢复所有订阅及自定义规则。',
              '选择备份文件并恢复', false, (): void => {
                this.onImportClick();
              })
            if (this.hasRecovery) {
              this.BackupCard('恢复前快照',
                '返回上次导入前的订阅和设置。快照使用设备密钥加密。',
                '查看并恢复快照', false, (): void => { this.restoreRecoverySnapshot(); })
            }

            if (this.toastMsg.length > 0) {
              Text(this.toastMsg)
                .fontSize(11.5).fontWeight(FontWeight.Bold).fontColor(Color.White)
                .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                .borderRadius(9999).backgroundColor(TunBoxColors.success)
                .width('100%').textAlign(TextAlign.Center)
                .transition(TunBoxMotion.revealDown())
            }
            Blank().height(TunBoxGeometry.dockClearance())
          }
          .width('100%')
          .padding({
            left: TunBoxGeometry.pagePadding, right: TunBoxGeometry.pagePadding, top: 8, bottom: 24
          })
        }.edgeEffect(EdgeEffect.Spring)
        .fadingEdge(true, { fadingEdgeLength: LengthMetrics.vp(TunBoxGeometry.scrollFadeEdge) })
        .width('100%').layoutWeight(1)
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
      }
      .width('100%').height('100%')
    }
    .width('100%').height('100%')
  }
}

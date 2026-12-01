import { common } from '@kit.AbilityKit';
import { formBindingData, formProvider } from '@kit.FormKit';
import { FormCardStyle } from '../commons/services/FormCardStyle';
import { AppLogger } from '../commons/utils/AppLogger';
import { FormRouteBinding, FormRouteChoice, ROUTE_FORM_NAME } from '../commons/services/FormRouteBinding';
import { FormStateSync } from '../commons/services/FormStateSync';
import { SubscriptionService } from '../commons/services/SubscriptionService';
import { Subscription } from '../commons/models/Subscription';
import { ProfileRepository } from '../commons/tunbox/ProfileRepository';

@Entry
@Component
struct FormCardEditPage {
  @State currentStyle: string = '';
  @State busy: boolean = false;
  @State failed: boolean = false;
  @State private routeEditor: boolean = false;
  @State private routeLoading: boolean = true;
  @State private routeChoices: FormRouteChoice[] = [];
  @State private boundProfile: string = '';
  private formId: string = '';
  private previewFormId: string = '';
  private context: common.FormEditExtensionContext | undefined = undefined;

  aboutToAppear(): void {
    const storage = this.getUIContext().getSharedLocalStorage();
    this.formId = storage?.get<string>('formId') ?? '';
    this.previewFormId = storage?.get<string>('previewFormId') ?? '';
    this.context = storage?.get<common.FormEditExtensionContext>('formEditContext');
    this.loadForm();
  }

  private async loadForm(): Promise<void> {
    const context = this.context;
    if (context === undefined || !FormCardStyle.validId(this.formId)) {
      this.failed = true;
      return;
    }
    try {
      const form = await formProvider.getPublishedRunningFormInfoById(this.formId);
      if (form.formName === ROUTE_FORM_NAME) {
        this.routeEditor = true;
        const subscriptions = SubscriptionService.instance();
        await subscriptions.init(context);
        this.routeChoices = subscriptions.subscriptions
          .filter((sub: Subscription): boolean => sub.enabled && ProfileRepository.exists(sub.id))
          .map((sub: Subscription): FormRouteChoice => new FormRouteChoice(sub.id, sub.name));
        this.boundProfile = FormRouteBinding.read(context, this.formId).profileId;
        return;
      }
      this.currentStyle = FormCardStyle.read(context, this.formId, form.formName);
      this.failed = this.currentStyle.length === 0;
    } catch (error) {
      AppLogger.warn('FormCardEditPage', AppLogger.errText(error));
      this.failed = true;
    } finally {
      this.routeLoading = false;
    }
  }

  private async bindRoute(choice: FormRouteChoice): Promise<void> {
    const context = this.context;
    if (context === undefined || this.busy || this.boundProfile === choice.profileId) { return; }
    this.busy = true;
    this.failed = false;
    try {
      FormRouteBinding.save(context, this.formId, choice);
      this.boundProfile = choice.profileId;
      if (FormCardStyle.validId(this.previewFormId) && this.previewFormId !== this.formId) {
        const preview = FormRouteBinding.data(context, this.formId);
        preview.routeFormId = this.previewFormId;
        await formProvider.updateForm(this.previewFormId, formBindingData.createFormBindingData(preview));
      }
      await FormStateSync.refreshOne(context, this.formId, ROUTE_FORM_NAME);
    } catch (error) {
      AppLogger.warn('FormCardEditPage', AppLogger.errText(error));
      this.failed = true;
    } finally { this.busy = false; }
  }

  private async select(style: string): Promise<void> {
    const context = this.context;
    if (context === undefined || this.busy || this.currentStyle.length === 0 || style === this.currentStyle) {
      return;
    }
    this.busy = true;
    this.failed = false;
    const previous = this.currentStyle;
    try {
      FormCardStyle.save(context, this.formId, style);
      const fields: Record<string, string> = { 'cardStyle': style };
      const data = formBindingData.createFormBindingData(fields);
      try {
        await formProvider.updateForm(this.formId, data);
      } catch (error) {
        FormCardStyle.save(context, this.formId, previous);
        throw new Error(AppLogger.errText(error));
      }
      this.currentStyle = style;
      if (FormCardStyle.validId(this.previewFormId) && this.previewFormId !== this.formId) {
        await formProvider.updateForm(this.previewFormId, data).catch((error: Error): void => {
          AppLogger.warn('FormCardEditPage', AppLogger.errText(error));
        });
      }
    } catch (error) {
      AppLogger.warn('FormCardEditPage', AppLogger.errText(error));
      this.failed = true;
    } finally {
      this.busy = false;
    }
  }

  @Builder
  StyleOption(style: string, label: Resource) {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Row({ space: 8 }) {
        Text(label)
          .fontSize(15)
          .fontColor($r('app.color.form_text_primary'))
          .layoutWeight(1)
        if (this.currentStyle === style) {
          Image($r('app.media.ic_check'))
            .width(16).height(16)
            .fillColor($r('app.color.form_download_speed'))
        }
      }
      .width('100%')
    }
    .width('100%')
    .height(44)
    .padding({ left: 12, right: 12 })
    .borderRadius(10)
    .backgroundColor($r('app.color.form_panel_background'))
    .enabled(this.currentStyle.length > 0 && !this.busy)
    .accessibilityText(label)
    .accessibilitySelected(this.currentStyle === style)
    .onClick(() => { this.select(style); })
  }

  build() {
    Scroll() {
      Column({ space: 6 }) {
        if (this.routeEditor) {
          Text('这张卡片的订阅').fontSize(13).width('100%').fontColor($r('app.color.form_text_secondary'))
          if (this.routeLoading || this.routeChoices.length === 0) {
            Text(this.routeLoading ? '正在读取订阅…' : '请先在 TunboxSub 中导入并启用订阅。')
              .fontSize(12).width('100%').fontColor($r('app.color.form_text_secondary'))
          }
          ForEach(this.routeChoices, (choice: FormRouteChoice) => {
            Button(choice.title + (this.boundProfile === choice.profileId ? ' · 已绑定' : ''))
              .height(44).width('100%').fontSize(13)
              .accessibilitySelected(this.boundProfile === choice.profileId).enabled(!this.busy)
              .onClick((): void => { this.bindRoute(choice); })
          }, (choice: FormRouteChoice): string => choice.profileId)
          if (this.boundProfile.length > 0) {
            Button('解除绑定').height(40).width('100%').enabled(!this.busy)
              .onClick((): void => { this.bindRoute(new FormRouteChoice()); })
          }
        } else {
          Text($r('app.string.form_edit_style'))
            .fontSize(13)
            .fontColor($r('app.color.form_text_secondary'))
            .width('100%')
          this.StyleOption('classic', $r('app.string.form_edit_classic'))
          this.StyleOption('power', $r('app.string.form_edit_power'))
          this.StyleOption('slider', $r('app.string.form_edit_slider'))
        }
        if (this.failed) {
          Text(!this.routeEditor && this.currentStyle.length === 0
            ? $r('app.string.form_edit_unavailable') : $r('app.string.form_edit_retry'))
            .fontSize(12)
            .fontColor($r('app.color.form_status_failed'))
            .width('100%')
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 4, bottom: 8 })
    }
    .width('100%')
    .scrollBar(BarState.Off)
  }
}

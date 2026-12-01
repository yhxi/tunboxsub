/**
 * TunBox 桌面服务卡片 FormExtensionAbility。
 * 卡片点击在后台执行，生命周期回调只读取本地节点、进程状态、应用内存和公网 IP 缓存做轻量校准。
 */
import FormExtensionAbility from '@ohos.app.form.FormExtensionAbility';
import formBindingData from '@ohos.app.form.formBindingData';
import type Want from '@ohos.app.ability.Want';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { VpnQuickStart } from '../commons/services/VpnQuickStart';
import { FormStateSync, FormStateSnapshot, TOGGLE_FORM_NAME } from '../commons/services/FormStateSync';
import { FormInfoMetrics } from '../commons/services/FormInfoMetrics';
import { formProvider } from '@kit.FormKit';
import { EDITED_FORM_ID, FORM_EDIT_ABILITY, FormCardStyle } from '../commons/services/FormCardStyle';
import { FormCardLatency } from '../commons/services/FormCardLatency';
import { FormRouteBinding, ROUTE_FORM_NAME } from '../commons/services/FormRouteBinding';

const TAG = 'EntryFormAbility';
const FORM_ID_KEY = 'ohos.extra.param.key.form_identity';
const FORM_NAME_KEY = 'ohos.extra.param.key.form_name';

export default class EntryFormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    const formId = this.formIdFromWant(want);
    const formName = this.formNameFromWant(want);
    hilog.info(0x5256, TAG, `onAddForm formId=${formId} formName=${formName}`);
    // 卡片进程一挂载就开始权威对账：这是 QuickToggleAbility 自毁后唯一仍能
    // 持续发现"内核已死/心跳超时"并把卡片改成已断开的通道。
    FormStateSync.startReconcile(this.context);

    // FormKit 要求同步返回。先用本地进程/心跳的即时结果避免已连接时闪成未连接，
    // 随后异步读取持久化节点，并按卡片类型补充内存和缓存公网 IP。
    const initial = FormStateSync.immediate(this.context);
    const editedFormId = `${want.parameters?.[EDITED_FORM_ID] ?? ''}`;
    if (formName === ROUTE_FORM_NAME) {
      if (formId.length > 0) { this.calibrateOne(formId, formName); }
      const card = FormRouteBinding.data(this.context, editedFormId || formId, initial.stateLabel);
      card.routeFormId = formId;
      return formBindingData.createFormBindingData(card);
    }
    const style = FormCardStyle.read(this.context, editedFormId.length > 0 ? editedFormId : formId, formName);
    if (style.length > 0) {
      initial.cardStyle = style;
    }
    if (formId.length > 0) {
      this.calibrateOne(formId, formName);
    }
    return formBindingData.createFormBindingData(initial);
  }

  onCastToNormalForm(formId: string): void {
    hilog.info(0x5256, TAG, `onCastToNormalForm formId=${formId}`);
    this.calibrateOne(formId);
  }

  onUpdateForm(formId: string): void {
    hilog.info(0x5256, TAG, `onUpdateForm formId=${formId}`);
    FormStateSync.startReconcile(this.context);
    this.calibrateOne(formId);
  }

  onRemoveForm(formId: string): void {
    FormCardStyle.remove(this.context, formId);
    FormRouteBinding.remove(this.context, formId);
  }

  onChangeFormVisibility(newStatus: Record<string, number>): void {
    FormStateSync.startReconcile(this.context);
    for (const formId of Object.keys(newStatus)) {
      if (newStatus[formId] > 0) {
        this.calibrateOne(formId);
      }
    }
  }

  /** 卡片 postCardAction('message') 入口，后台执行且不打开页面。 */
  onFormEvent(formId: string, event: string): void {
    let payload: Record<string, string>;
    try {
      payload = JSON.parse(event) as Record<string, string>;
      if (payload === null || typeof payload !== 'object') { return; }
    } catch (error) {
      hilog.warn(0x5256, TAG, 'onFormEvent bad payload');
      return;
    }
    const command = payload['command'] ?? '';

    if (command === 'test_node_latency') {
      if (typeof payload['nodeName'] === 'string' && typeof payload['stateCode'] === 'string') {
        FormCardLatency.test(this.context, formId, payload['nodeName'], payload['stateCode']);
      }
      return;
    }

    if (command === 'edit_card' && FormCardStyle.validId(formId)) {
      try {
        formProvider.openFormEditAbility(FORM_EDIT_ABILITY, formId);
      } catch (_error) {
        hilog.warn(0x5256, TAG, 'open card editor failed');
      }
      return;
    }

    if (command === 'refresh_public_ip') {
      if (VpnQuickStart.isBusy()) {
        return;
      }
      FormInfoMetrics.refreshPublicIp(this.context, true).then((): Promise<void> => {
        return FormStateSync.refreshOne(this.context, formId);
      }).catch((): void => {
        hilog.warn(0x5256, TAG, 'public IP refresh failed');
      });
      return;
    }

    if (command !== 'toggle') {
      return;
    }
    // 兼容通道（2026-09-18）：升级后卡片的新点击走 router→QuickToggleAbility（守护驻留）。
    // 旧卡片实例仍可能发 message toggle，这里保留内联执行作为降级路径；宿主被回收时
    // 该路径的会话会失去驻留（真机实证），仅作兜底。
    // 卡片进程保活：确保对账定时器在跑（QuickToggleAbility 自毁后由它持续纠偏）。
    FormStateSync.startReconcile(this.context);
    // toggle 必须始终交给 VpnQuickStart。连接操作进行中再次收到 toggle 时，
    // VpnQuickStart 会记录 pending disconnect 并使旧 connect 代际失效；
    // 不能在 FormExtensionAbility 这一层用 busy 判断吞掉用户的断开意图。
    VpnQuickStart.run('toggle', this.context).then((): Promise<FormStateSnapshot> => {
      // 操作结束立即按权威状态对账一次，杜绝"操作完成但卡片仍是旧状态"。
      return FormStateSync.reconcile(this.context);
    }).catch((): void => {
      hilog.warn(0x5256, TAG, 'toggle failed');
    });
  }

  onDestroy(): void {
    // 停止权威对账定时器，避免进程销毁后残留回调。
    FormStateSync.stopReconcile();
  }

  onConfigurationUpdate(config: Record<string, Object>): void {
    FormStateSync.reconcile(this.context).catch((): void => {
      hilog.warn(0x5256, TAG, 'configuration refresh failed');
    });
  }

  private calibrateOne(formId: string, formName: string = ''): void {
    FormStateSync.refreshOne(this.context, formId, formName).catch((): void => {
      hilog.warn(0x5256, TAG, `calibrate failed formId=${formId}`);
    });
  }

  private formIdFromWant(want: Want): string {
    const parameters = want.parameters;
    if (parameters === undefined || parameters === null) {
      return '';
    }
    return `${parameters[FORM_ID_KEY] ?? ''}`;
  }

  private formNameFromWant(want: Want): string {
    const parameters = want.parameters;
    if (parameters === undefined || parameters === null) {
      return TOGGLE_FORM_NAME;
    }
    const formName = `${parameters[FORM_NAME_KEY] ?? ''}`;
    return formName.length > 0 ? formName : TOGGLE_FORM_NAME;
  }
}

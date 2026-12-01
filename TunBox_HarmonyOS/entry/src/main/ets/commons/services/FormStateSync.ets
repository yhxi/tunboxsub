/**
 * 桌面服务卡片状态同步。
 *
 * 从当前 VPN 会话校准状态，并向系统已添加的卡片发布 BindingData。
 */
import { formBindingData, formInfo, formProvider } from '@kit.FormKit';
import { FormRouteBinding, ROUTE_FORM_NAME } from './FormRouteBinding';
import { BusinessError } from '@kit.BasicServicesKit';
import { UnifiedScheduler } from './UnifiedScheduler';
import { ConnectionOrchestrator, ConnState } from './ConnectionOrchestrator';
import { ConnEvent, ConnEventKind, ConnectionEvents } from './ConnectionEvents';
import { SettingsService } from './SettingsService';
import { SubscriptionService } from './SubscriptionService';
import { ProxyNode } from '../models/ProxyNode';
import { AutoSelectModes } from '../models/AppSettings';
import { AppLogger } from '../utils/AppLogger';
import { FormInfoMetrics } from './FormInfoMetrics';

const TAG = 'FormStateSync';
export const TOGGLE_FORM_NAME = 'TunBoxToggleCard';
export const INFO_FORM_NAME = 'TunBoxInfoCard';
const DURATION_FORM_NAMES = [TOGGLE_FORM_NAME, 'TunBoxPowerToggleCard', 'TunBoxSliderToggleCard'];
/** 权威对账间隔：内核崩溃/心跳超时后最长 3s 内卡片即变为已断开 */
const RECONCILE_INTERVAL_MS = 3000;

export enum FormStateCode {
  DISCONNECTED = 'disconnected',
  CONNECTING = 'connecting',
  CONNECTED = 'connected',
  DISCONNECTING = 'disconnecting',
  RECOVERING = 'recovering',
  NO_NODE = 'no_node',
  FAILED = 'failed'
}

/** 使用 class 避免 ArkTS 无类型对象字面量，同时直接作为 Form BindingData。 */
export class FormStateSnapshot {
  // 仅初始化或编辑卡片时携带样式，常规状态推送只更新连接数据。
  cardStyle?: string;
  stateCode: string = FormStateCode.DISCONNECTED;
  stateLabel: string = '未连接';
  nodeName: string = '未选择节点';
  actionLabel: string = '连接';
  busy: boolean = false;
  memoryText: string = '--';
  publicIp: string = '--';
  uploadSpeedText: string = '0 B/s';
  downloadSpeedText: string = '0 B/s';
  connectionDurationText: string = '00:00:00';
  connectionMinutes: number = -1;
  proxyChainEntry: string = '';
  accessibilityLabel: string = 'TunboxSub，未连接，未选择节点，连接';
}

export class FormStateSync {
  /** FormKit 写入按顺序执行，慢速校准在队列外读取。 */
  private static publishTail: Promise<void> = Promise.resolve();
  private static publishRevision: number = 0;
  /** 权威对账定时器：卡片进程存活期间持续把真实状态纠偏回全部卡片。 */
  private static reconcileTimer: number = -1;
  private static reconcileContext: Context | null = null;
  /** 慢设备或存储繁忙时禁止 3s 对账任务重入。 */
  private static reconcileRunning: boolean = false;
  private static lastDurationStartedAt: number = 0;
  private static lastDurationMinutes: number = -1;

  static disconnected(nodeName: string = ''): FormStateSnapshot {
    return FormStateSync.createSnapshot(FormStateCode.DISCONNECTED, nodeName);
  }

  static connecting(nodeName: string): FormStateSnapshot {
    return FormStateSync.createSnapshot(FormStateCode.CONNECTING, nodeName);
  }

  static connected(nodeName: string, startedAt: number = ConnectionOrchestrator.instance().startedAt,
    proxyChainEntry: string = ConnectionOrchestrator.instance().activeProxyChainEntry(nodeName)): FormStateSnapshot {
    const snapshot = FormStateSync.createSnapshot(FormStateCode.CONNECTED, nodeName);
    snapshot.proxyChainEntry = proxyChainEntry;
    if (Number.isFinite(startedAt) && startedAt > 0) {
      snapshot.connectionMinutes = Math.max(0, Math.floor((Date.now() - startedAt) / 60000));
    }
    return snapshot;
  }

  static disconnecting(nodeName: string): FormStateSnapshot {
    return FormStateSync.createSnapshot(FormStateCode.DISCONNECTING, nodeName);
  }

  static recovering(nodeName: string): FormStateSnapshot {
    return FormStateSync.createSnapshot(FormStateCode.RECOVERING, nodeName);
  }

  static noNode(): FormStateSnapshot {
    return FormStateSync.createSnapshot(FormStateCode.NO_NODE, '未选择节点');
  }

  static failed(nodeName: string = ''): FormStateSnapshot {
    return FormStateSync.createSnapshot(FormStateCode.FAILED, nodeName);
  }

  private static stopUnconfirmed(nodeName: string): FormStateSnapshot {
    const snapshot = FormStateSync.createSnapshot(FormStateCode.CONNECTED, nodeName);
    snapshot.stateLabel = '断开未确认';
    snapshot.actionLabel = '重试断开';
    snapshot.accessibilityLabel = `TunboxSub，${snapshot.stateLabel}，${snapshot.nodeName}，${snapshot.actionLabel}`;
    return snapshot;
  }

  /**
   * 为 onAddForm 的同步返回提供即时状态。只读取进程状态和本地心跳，
   * 不执行异步初始化；完整权威判定由随后的 calibrate()/reconcile() 回填。
   * 注意：这里绝不凭进程内 state 报"已连接" —— 新进程 state 恒为 DISCONNECTED，
   * 唯一可信证据是心跳新鲜/存活标记。
   */
  static immediate(context: Context): FormStateSnapshot {
    const orchestrator = ConnectionOrchestrator.instance();
    orchestrator.init(context);
    if (orchestrator.state === ConnState.CONNECTING) {
      return FormStateSync.connecting('');
    }
    if (orchestrator.state === ConnState.DISCONNECTING) {
      return FormStateSync.disconnecting('');
    }
    if (orchestrator.state === ConnState.ERROR && orchestrator.hasUnconfirmedStop()) {
      return FormStateSync.stopUnconfirmed(orchestrator.currentNodeName());
    }
    if (orchestrator.state === ConnState.RECOVERING) {
      return FormStateSync.recovering('');
    }
    // 心跳新鲜或存活标记存在 = 内核确实在跑（与持久化意图一致地报已连接）。
    if (orchestrator.state === ConnState.CONNECTED || orchestrator.isTunnelAlive()) {
      const startedAt = orchestrator.state === ConnState.CONNECTED ? orchestrator.startedAt : 0;
      return FormStateSync.connected(orchestrator.currentNodeName(), startedAt);
    }
    if (orchestrator.lastError.length > 0) {
      return FormStateSync.failed('');
    }
    return FormStateSync.disconnected('');
  }

  /**
   * 读取本地持久化节点和隧道心跳，生成真实快照。
   * 可安全用于 onAddForm/onUpdateForm/onChangeFormVisibility。
   */
  static async calibrate(context: Context): Promise<FormStateSnapshot> {
    try {
      await SettingsService.init(context);
      const orchestrator = ConnectionOrchestrator.instance();
      orchestrator.init(context);

      // 过渡态和在线出口可直接读取，无需等待订阅列表或凭据恢复。
      if (orchestrator.state === ConnState.CONNECTING) {
        return FormStateSync.connecting(orchestrator.currentNodeName());
      }
      if (orchestrator.state === ConnState.DISCONNECTING) {
        return FormStateSync.disconnecting(orchestrator.currentNodeName());
      }
      if (orchestrator.state === ConnState.ERROR && orchestrator.hasUnconfirmedStop()) {
        return FormStateSync.stopUnconfirmed(orchestrator.currentNodeName());
      }
      if (orchestrator.state === ConnState.RECOVERING || orchestrator.state === ConnState.RECONNECTING) {
        return FormStateSync.recovering(orchestrator.currentNodeName());
      }
      const authority = await orchestrator.authorityState();
      if (authority.connected && authority.nodeName.length > 0) {
        return FormStateSync.connected(authority.nodeName, authority.startedAt, authority.proxyChainEntry);
      }
      const subscriptions = SubscriptionService.instance();
      await subscriptions.initForConnection(context);
      const settings = await SettingsService.load();
      const selected: ProxyNode | null = subscriptions.resolveUserPreference(
        settings.preferredNodeId, settings.preferredNodeName)
        ?? subscriptions.fallbackConnectionNode();
      const nodeName = selected === null ? '' : settings.autoSelectMode === AutoSelectModes.AUTO
        ? '自动选择' : selected.name;
      if (authority.connected) {
        return FormStateSync.connected(nodeName, authority.startedAt, authority.proxyChainEntry);
      }
      if (selected === null) {
        return FormStateSync.noNode();
      }
      // 用户期望连接但内核已死：明确报"已断开"，不再残留「已连接/断开」按钮。
      if (authority.desiredConnected) {
        AppLogger.warn(TAG, `tunnel lost (${authority.reason}); publishing disconnected`);
        return FormStateSync.disconnected(nodeName);
      }
      if (orchestrator.lastError.length > 0) {
        return FormStateSync.failed(nodeName);
      }
      return FormStateSync.disconnected(nodeName);
    } catch (error) {
      AppLogger.warn(TAG, `calibrate failed: ${AppLogger.errText(error)}`);
      return FormStateSync.disconnected();
    }
  }

  /** 复用连接宿主的流量采样，在整分钟变化时刷新桌面时长。 */
  static watchConnection(context: Context): () => void {
    const token = ConnectionEvents.subscribe((event: ConnEvent): void => {
      const durationOnly = event.kind === ConnEventKind.TRAFFIC;
      if (!durationOnly && event.kind !== ConnEventKind.STATE && event.kind !== ConnEventKind.EXIT) { return; }
      const orchestrator = ConnectionOrchestrator.instance();
      const startedAt = orchestrator.startedAt;
      const minutes = Math.max(0, Math.floor((Date.now() - startedAt) / 60000));
      if (durationOnly && (orchestrator.state !== ConnState.CONNECTED || orchestrator.isDisconnectRequested()
        || startedAt <= 0 || (startedAt === FormStateSync.lastDurationStartedAt
          && minutes === FormStateSync.lastDurationMinutes))) { return; }
      const target = orchestrator.state === ConnState.CONNECTED && !orchestrator.isDisconnectRequested()
        ? orchestrator.getCurrentConnectionTarget() : null;
      if (target === null || target.nodeName.length === 0) {
        if (!durationOnly) {
          FormStateSync.lastDurationStartedAt = 0;
          FormStateSync.reconcile(context).catch((error: Error): void => {
            AppLogger.warn(TAG, `connection update failed: ${error.message}`);
          });
        }
        return;
      }
      const snapshot = FormStateSync.connected(target.nodeName, startedAt);
      FormStateSync.lastDurationStartedAt = startedAt;
      FormStateSync.lastDurationMinutes = snapshot.connectionMinutes;
      const revision = FormStateSync.publishRevision;
      const task = durationOnly
        ? FormStateSync.enqueuePublish(async (): Promise<void> => {
          if (revision === FormStateSync.publishRevision) {
            await FormStateSync.publishSnapshot(context, snapshot, true);
          }
        })
        : FormStateSync.publish(context, snapshot);
      task.catch((error: Error): void => {
        AppLogger.warn(TAG, `connection update failed: ${AppLogger.errText(error)}`);
      });
    });
    return (): void => { ConnectionEvents.unsubscribe(token); };
  }

  static async reconcile(context: Context): Promise<FormStateSnapshot> {
    const revision = ++FormStateSync.publishRevision;
    const snapshot = await FormStateSync.calibrate(context);
    return FormStateSync.enqueuePublish(async (): Promise<FormStateSnapshot> => {
      if (revision === FormStateSync.publishRevision) {
        await FormStateSync.publishSnapshot(context, snapshot);
      }
      return snapshot;
    });
  }

  /** 新增时优先用 Want 中的类型，既有实例通过系统查询（包括原先丢登记的卡片）。 */
  static async refreshOne(context: Context, formId: string, formName: string = ''): Promise<void> {
    const revision = FormStateSync.publishRevision;
    const name = formName.length > 0 ? formName : (await formProvider.getPublishedRunningFormInfoById(formId)).formName;
    // 卡片可见性刷新可能等待控制器或订阅读盘。只将最终 IPC 写入放进发布队列。
    const snapshot = await FormStateSync.calibrate(context);
    const payload = name === INFO_FORM_NAME ? await FormStateSync.withInfoMetrics(context, snapshot) : snapshot;
    await FormStateSync.enqueuePublish(async (): Promise<void> => {
      if (revision === FormStateSync.publishRevision) {
        if (name === ROUTE_FORM_NAME) {
          await FormRouteBinding.publish(context, formId, snapshot.stateLabel, snapshot.nodeName,
            snapshot.stateCode === FormStateCode.CONNECTED, snapshot.busy);
        } else {
          await FormStateSync.updateOne(formId, payload);
        }
      }
    });
  }

  static publish(context: Context, snapshot: FormStateSnapshot): Promise<void> {
    ++FormStateSync.publishRevision;
    return FormStateSync.enqueuePublish((): Promise<void> =>
      FormStateSync.publishSnapshot(context, snapshot));
  }

  private static enqueuePublish<T>(operation: () => Promise<T>): Promise<T> {
    const task = FormStateSync.publishTail.then(operation);
    FormStateSync.publishTail = task.then((): void => {}, (): void => {});
    return task;
  }

  private static async publishSnapshot(context: Context, snapshot: FormStateSnapshot,
    durationOnly: boolean = false): Promise<void> {
    let records: formInfo.RunningFormInfo[];
    try {
      records = await formProvider.getPublishedRunningFormInfos();
    } catch (error) {
      AppLogger.warn(TAG, `list desktop cards failed: ${AppLogger.errText(error)}`);
      return;
    }
    let infoSnapshot: Promise<FormStateSnapshot> | null = null;
    const updates: Promise<void>[] = [];
    for (const record of records) {
      if (durationOnly && !DURATION_FORM_NAMES.includes(record.formName)) { continue; }
      if (record.formName === ROUTE_FORM_NAME) {
        updates.push(FormRouteBinding.publish(context, record.formId, snapshot.stateLabel, snapshot.nodeName,
          snapshot.stateCode === FormStateCode.CONNECTED, snapshot.busy).catch((): void => {}));
      } else if (record.formName === INFO_FORM_NAME) {
        if (infoSnapshot === null) {
          infoSnapshot = FormStateSync.withInfoMetrics(context, snapshot);
        }
        updates.push(FormStateSync.publishOne(record.formId, infoSnapshot));
      } else {
        updates.push(FormStateSync.publishOne(record.formId, Promise.resolve(snapshot)));
      }
    }
    await Promise.all(updates);
  }

  private static async publishOne(formId: string, snapshot: Promise<FormStateSnapshot>): Promise<void> {
    try {
      await FormStateSync.updateOne(formId, await snapshot);
    } catch (error) {
      // 单个卡片的 IPC 失败由下一次状态推送或生命周期对账修复。
      AppLogger.warn(TAG, `updateForm failed: formId=${formId} ${AppLogger.errText(error)}`);
    }
  }

  private static async updateOne(formId: string, snapshot: FormStateSnapshot): Promise<void> {
    const data = formBindingData.createFormBindingData(snapshot);
    try {
      await formProvider.updateForm(formId, data);
    } catch (error) {
      const code = (error as BusinessError).code;
      // FormKit 短暂断开后可重试；卡片已删除时等待系统刷新实例列表。
      if (code !== 16500050 && code !== 16500060 && code !== 16501000) {
        throw new Error(AppLogger.errText(error));
      }
      await new Promise<void>((resolve) => setTimeout((): void => resolve(), 150));
      await formProvider.updateForm(formId, data);
    }
  }

  private static createSnapshot(stateCode: FormStateCode, nodeName: string): FormStateSnapshot {
    const snapshot = new FormStateSnapshot();
    snapshot.stateCode = stateCode;
    snapshot.nodeName = nodeName.length > 0 ? nodeName : '未选择节点';
    if (stateCode === FormStateCode.CONNECTING) {
      snapshot.stateLabel = '连接中';
      snapshot.actionLabel = '取消';
      snapshot.busy = true;
    } else if (stateCode === FormStateCode.CONNECTED) {
      snapshot.stateLabel = '已连接';
      snapshot.actionLabel = '断开';
    } else if (stateCode === FormStateCode.DISCONNECTING) {
      snapshot.stateLabel = '断开中';
      snapshot.actionLabel = '断开中';
      snapshot.busy = true;
    } else if (stateCode === FormStateCode.RECOVERING) {
      snapshot.stateLabel = '恢复中';
      snapshot.actionLabel = '取消';
      snapshot.busy = true;
    } else if (stateCode === FormStateCode.NO_NODE) {
      snapshot.stateLabel = '无可用节点';
      snapshot.actionLabel = '打开应用';
    } else if (stateCode === FormStateCode.FAILED) {
      snapshot.stateLabel = '连接失败';
      snapshot.actionLabel = '重试';
    } else {
      snapshot.stateLabel = '未连接';
      snapshot.actionLabel = '连接';
    }
    snapshot.accessibilityLabel = `TunboxSub，${snapshot.stateLabel}，当前节点${snapshot.nodeName}，${snapshot.actionLabel}`;
    return snapshot;
  }

  static startReconcile(context: Context): void {
    FormStateSync.reconcileContext = context;
    if (FormStateSync.reconcileTimer >= 0) {
      return;
    }
    FormStateSync.reconcileTimer = UnifiedScheduler.every((): void => {
      const active = FormStateSync.reconcileContext;
      if (active === null || FormStateSync.reconcileRunning) {
        return;
      }
      FormStateSync.reconcileRunning = true;
      FormStateSync.reconcile(active).catch((error: Error): void => {
        AppLogger.warn(TAG, `reconcile failed: ${error.message}`);
      }).finally((): void => {
        FormStateSync.reconcileRunning = false;
      });
    }, RECONCILE_INTERVAL_MS);
  }

  static stopReconcile(): void {
    if (FormStateSync.reconcileTimer >= 0) {
      UnifiedScheduler.clear(FormStateSync.reconcileTimer);
      FormStateSync.reconcileTimer = -1;
    }
    FormStateSync.reconcileContext = null;
    FormStateSync.reconcileRunning = false;
  }

  static isReconcileRunning(): boolean {
    return FormStateSync.reconcileTimer >= 0;
  }

  private static async withInfoMetrics(context: Context,
    source: FormStateSnapshot): Promise<FormStateSnapshot> {
    const snapshot = FormStateSync.copySnapshot(source);
    snapshot.memoryText = await FormInfoMetrics.memoryText();
    snapshot.publicIp = await FormInfoMetrics.cachedPublicIp(context);
    const orchestrator = ConnectionOrchestrator.instance();
    snapshot.uploadSpeedText = FormStateSync.formatSpeed(orchestrator.traffic.uploadSpeed);
    snapshot.downloadSpeedText = FormStateSync.formatSpeed(orchestrator.traffic.downloadSpeed);
    const seconds = orchestrator.startedAt > 0 ? Math.max(0, Math.floor((Date.now() - orchestrator.startedAt) / 1000)) : 0;
    const h = Math.floor(seconds / 3600).toString().padStart(2, '0');
    const m = Math.floor((seconds % 3600) / 60).toString().padStart(2, '0');
    const s = (seconds % 60).toString().padStart(2, '0');
    snapshot.connectionDurationText = `${h}:${m}:${s}`;
    return snapshot;
  }

  private static formatSpeed(bytesPerSecond: number): string {
    if (!Number.isFinite(bytesPerSecond) || bytesPerSecond <= 0) {
      return '0 B/s';
    }
    if (bytesPerSecond < 1024) {
      return `${Math.round(bytesPerSecond)} B/s`;
    }
    if (bytesPerSecond < 1024 * 1024) {
      return `${(bytesPerSecond / 1024).toFixed(1)} KB/s`;
    }
    return `${(bytesPerSecond / (1024 * 1024)).toFixed(1)} MB/s`;
  }

  private static copySnapshot(source: FormStateSnapshot): FormStateSnapshot {
    const target = new FormStateSnapshot();
    target.stateCode = source.stateCode;
    target.stateLabel = source.stateLabel;
    target.nodeName = source.nodeName;
    target.actionLabel = source.actionLabel;
    target.busy = source.busy;
    target.memoryText = source.memoryText;
    target.publicIp = source.publicIp;
    target.uploadSpeedText = source.uploadSpeedText;
    target.downloadSpeedText = source.downloadSpeedText;
    target.connectionDurationText = source.connectionDurationText;
    target.connectionMinutes = source.connectionMinutes;
    target.proxyChainEntry = source.proxyChainEntry;
    target.accessibilityLabel = source.accessibilityLabel;
    return target;
  }

}

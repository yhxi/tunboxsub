/**
 * 后台快捷连接/断开入口，桌面快捷方式与服务卡片共用。
 *
 * 入口使用进程级互斥。操作开始即向全部卡片发布忙碌态，完成后发布
 * 真实最终状态，避免多个卡片或连续点击重复拉起、停止 VPN。
 */
import { SettingsService } from './SettingsService';
import { SubscriptionService } from './SubscriptionService';
import { ConnectionOrchestrator, ConnState } from './ConnectionOrchestrator';
import { FormStateSync, FormStateSnapshot } from './FormStateSync';
import { ProxyNode } from '../models/ProxyNode';
import { AppLogger } from '../utils/AppLogger';
import { FormInfoMetrics } from './FormInfoMetrics';
import { isHeartbeatFresh } from './TunnelAuthority';
import { UiGuardian } from './UiGuardian';

const TAG = 'VpnQuickStart';

export class VpnQuickStart {
  /** 同一应用进程内所有快捷入口共享，防止多卡片并发执行切换。 */
  private static operation: Promise<string> | null = null;
  private static operationMode: string = '';
  /** 连接尚未完成时收到的明确断开意图，不能被进程级互斥吞掉。 */
  private static pendingDisconnect: boolean = false;
  /**
   * 最近一次执行的判定原因（可观测通道用）。
   * 形如 `already-connected(core-alive)` / `no-node` / `connect-failed(...)`，
   * 供 QuickToggleAbility 落盘到 vpn_shortcut_outcome.txt，便于事后定位
   * 「点了没反应」到底是已连接短路、无节点还是建连失败。
   */
  private static lastReason: string = '';

  static isBusy(): boolean {
    return VpnQuickStart.operation !== null;
  }

  static lastDetail(): string {
    return VpnQuickStart.lastReason;
  }

  static cancelInFlight(context: Context): void {
    if (VpnQuickStart.operation === null || VpnQuickStart.operationMode === 'stop'
      || VpnQuickStart.pendingDisconnect) { return; }
    const orchestrator = ConnectionOrchestrator.instance();
    orchestrator.init(context);
    VpnQuickStart.pendingDisconnect = true;
    orchestrator.requestDisconnect();
    VpnQuickStart.publishTransition(context, FormStateSync.disconnecting(orchestrator.currentNodeName()));
  }

  static cancelStartingFromToggle(context: Context): void {
    if (VpnQuickStart.operationMode === 'start') { VpnQuickStart.cancelInFlight(context); }
  }

  private static shouldStopToggle(orchestrator: ConnectionOrchestrator): boolean {
    return orchestrator.hasUnconfirmedStop() || orchestrator.hasPendingConnect()
      || orchestrator.state === ConnState.CONNECTING || orchestrator.state === ConnState.RECOVERING
      || orchestrator.state === ConnState.RECONNECTING || orchestrator.state === ConnState.DISCONNECTING
      || isHeartbeatFresh(orchestrator.heartbeatAgeMs());
  }

  static run(mode: string, context: Context): Promise<string> {
    if (VpnQuickStart.operation !== null) {
      if (mode === 'stop' || (mode === 'toggle' && VpnQuickStart.operationMode === 'start')) {
        if (VpnQuickStart.operationMode === 'stop') { return VpnQuickStart.operation; }
        VpnQuickStart.cancelInFlight(context);
        AppLogger.info(TAG, 'disconnect requested while connect operation is in progress');
        VpnQuickStart.lastReason = 'disconnect-during-connect';
        return VpnQuickStart.operation.then((outcome: string): Promise<string> =>
          outcome === 'off' ? Promise.resolve(outcome) : VpnQuickStart.run('stop', context));
      }
      AppLogger.info(TAG, 'duplicate quick request joined existing operation');
      VpnQuickStart.lastReason = 'joined-inflight-operation';
      return VpnQuickStart.operation;
    }
    VpnQuickStart.operationMode = mode;
    const task = VpnQuickStart.runExclusive(mode, context);
    VpnQuickStart.operation = task;
    task.finally((): void => {
      if (VpnQuickStart.operation === task) {
        VpnQuickStart.operation = null;
        VpnQuickStart.operationMode = '';
      }
      // 防御性复位：任何路径结束后都不得把「待断开」意图泄漏到下一次快捷执行。
      VpnQuickStart.pendingDisconnect = false;
    });
    return task;
  }

  private static async runExclusive(mode: string, context: Context): Promise<string> {
    let finalSnapshot: FormStateSnapshot = FormStateSync.disconnected();
    const startedAt = Date.now();
    try {
      const orchestrator = ConnectionOrchestrator.instance();
      orchestrator.init(context);
      if (mode === 'stop' || VpnQuickStart.pendingDisconnect
        || (mode === 'toggle' && VpnQuickStart.shouldStopToggle(orchestrator))) {
        // 卡片的明确停止指令不依赖冷启动进程能否及时读到连接快照。
        await SettingsService.init(context).catch((error: Error): void => {
          AppLogger.warn(TAG, 'stop settings unavailable: ' + AppLogger.errText(error));
        });
        return await VpnQuickStart.stop(context, orchestrator, orchestrator.currentNodeName(), 'explicit-stop');
      }

      await SettingsService.init(context);
      const subscriptions = SubscriptionService.instance();
      const authorityTask = orchestrator.authorityState();
      // 明确连接时可预读本地订阅；toggle 先确认意图，断开路径无需读订阅。
      const preparation = mode !== 'toggle' && orchestrator.state !== ConnState.CONNECTED
        ? subscriptions.initForConnection(context) : null;
      // 会话探活可能先短路返回，预读失败留给实际需要该数据的启动路径处理。
      preparation?.catch((): void => {});
      const authority = await authorityTask;
      const authorityAt = Date.now();
      if (VpnQuickStart.pendingDisconnect) { return await VpnQuickStart.stopCancelledStart(context, orchestrator); }
      if (mode === 'toggle' && (authority.connected || authority.coreAlive || VpnQuickStart.shouldStopToggle(orchestrator))) {
        return await VpnQuickStart.stop(context, orchestrator, authority.nodeName || orchestrator.currentNodeName(),
          `toggled-off(${authority.reason})`);
      }
      if (authority.connected) {
        finalSnapshot = FormStateSync.connected(authority.nodeName || orchestrator.currentNodeName(), authority.startedAt);
        await FormStateSync.publish(context, finalSnapshot);
        VpnQuickStart.lastReason = `already-connected(${authority.reason})`;
        return 'already';
      }

      VpnQuickStart.operationMode = 'start';
      UiGuardian.clearExternalCancelSuppression();
      const initialNodeName = orchestrator.currentNodeName();
      VpnQuickStart.publishTransition(context, FormStateSync.connecting(initialNodeName));
      await (preparation ?? subscriptions.initForConnection(context));
      const loadedAt = Date.now();
      if (VpnQuickStart.pendingDisconnect) { return await VpnQuickStart.stopCancelledStart(context, orchestrator); }

      // FlClash 照抄（2026-11-05）：信息条目过滤删除 —— 内核有此名即可选。
      // 【2026-10-25】resolvePreferenceHint：跨订阅旧偏好判无效 + 刷新 id 漂移按名重锚。
      const node: ProxyNode | null = await subscriptions.resolveConnectionTarget();
      if (VpnQuickStart.pendingDisconnect) { return await VpnQuickStart.stopCancelledStart(context, orchestrator); }

      if (node === null) {
        AppLogger.warn(TAG, 'quick start: no node available');
        finalSnapshot = FormStateSync.noNode();
        await FormStateSync.publish(context, finalSnapshot);
        VpnQuickStart.lastReason = 'no-node';
        return 'no_node';
      }

      if (node.name !== initialNodeName) {
        VpnQuickStart.publishTransition(context, FormStateSync.connecting(node.name));
      }
      const selectedAt = Date.now();
      const ok = await orchestrator.connect(node, subscriptions);
      const connectedAt = Date.now();
      if (VpnQuickStart.pendingDisconnect || orchestrator.isDisconnectRequested()) {
        return await VpnQuickStart.stop(context, orchestrator, node.name, 'disconnect-requested-during-connect');
      }
      finalSnapshot = ok
        ? FormStateSync.connected(orchestrator.currentNodeName() || node.name) : FormStateSync.failed(node.name);
      await FormStateSync.publish(context, finalSnapshot);
      if (VpnQuickStart.pendingDisconnect) { return await VpnQuickStart.stopCancelledStart(context, orchestrator); }
      AppLogger.info(TAG, `card timing: preflight=${authorityAt - startedAt}ms `
        + `dataWait=${loadedAt - authorityAt}ms selection=${selectedAt - loadedAt}ms `
        + `vpn=${connectedAt - selectedAt}ms `
        + `form=${Date.now() - connectedAt}ms total=${Date.now() - startedAt}ms`);
      if (ok) {
        FormInfoMetrics.refreshAfterVpnTransition(context);
      }
      AppLogger.info(TAG, `quick ${mode} => ${ok ? 'on' : 'failed'} (node=${node.name})`);
      VpnQuickStart.lastReason = ok ? 'connect-ok' : 'connect-failed';
      return ok ? 'on' : 'failed';
    } catch (error) {
      const message = AppLogger.errText(error);
      AppLogger.error(TAG, `quick start failed: ${message}`);
      VpnQuickStart.lastReason = `exception(${message})`;
      try {
        finalSnapshot = await FormStateSync.calibrate(context);
        if (finalSnapshot.busy) {
          finalSnapshot = FormStateSync.failed(finalSnapshot.nodeName);
        }
        await FormStateSync.publish(context, finalSnapshot);
      } catch (publishError) {
        AppLogger.warn(TAG, `failed to publish terminal state: ${AppLogger.errText(publishError)}`);
      }
      return 'failed';
    }
  }

  private static async stopCancelledStart(context: Context, orchestrator: ConnectionOrchestrator): Promise<string> {
    return VpnQuickStart.stop(context, orchestrator, orchestrator.currentNodeName(), 'cancelled-before-connect');
  }

  private static async stop(context: Context, orchestrator: ConnectionOrchestrator,
    nodeName: string, reason: string): Promise<string> {
    VpnQuickStart.operationMode = 'stop';
    VpnQuickStart.publishTransition(context, FormStateSync.disconnecting(nodeName));
    await orchestrator.disconnect();
    await FormStateSync.reconcile(context);
    FormInfoMetrics.refreshAfterVpnTransition(context);
    VpnQuickStart.lastReason = reason;
    return 'off';
  }

  private static publishTransition(context: Context, snapshot: FormStateSnapshot): void {
    // 状态按 FormStateSync 的写入队列推进，VPN 操作无需等桌面 IPC 或卡片重试。
    FormStateSync.publish(context, snapshot).catch((error: Error): void => {
      AppLogger.warn(TAG, `failed to publish transition: ${AppLogger.errText(error)}`);
    });
  }
}

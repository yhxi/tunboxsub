/**
 * 编排器链路自检探针（第二阶段集成层 · 小幅辅助文件）
 *
 * 职责:
 *   把 ConnectionOrchestrator 的真实运行态（订阅/节点/心跳/隧道标记/Clash API/DNS/出口/
 *   意图一致性）映射为 LinkHealthChecker 需要的 10 个探针 (LinkHealthProbes)。
 *
 * 设计约束:
 *   1) 只读 + 无副作用：探针只读取视图，不修改任何状态。
 *   2) 绝不 reject：所有失败都通过 ProbeOutcome.fail / skip 表达；底层 Promise 的
 *      异常由 LinkHealthChecker.withOutcomeTimeout 兜底，但这里也做防御。
 *   3) 视图由 ConnectionOrchestrator 实现（实现 OrchestratorHealthView），
 *      探针本身不反向依赖整个编排器，便于单测与离线校验。
 */
import { LinkHealthProbes, ProbeOutcome } from './LinkHealthChecker';

/** 编排器可提供的只读运行态视图（由 ConnectionOrchestrator 实现） */
export interface OrchestratorHealthView {
  /** 是否已加载订阅 */
  hasSubscriptions(): boolean;
  /** 当前订阅内节点数量 */
  subsNodeCount(): number;
  /** 连接时检查内核策略组，离线时检查可用的本地配置。 */
  checkCurrentNode(): Promise<ProbeOutcome>;
  /** 扩展进程心跳是否新鲜（内核存活） */
  isHeartbeatAlive(): boolean;
  /** 扩展进程报告的隧道状态，空字符串表示尚无证据。 */
  tunnelHealthPhase(): string;
  /** 持久化的用户连接意图 */
  isDesiredConnected(): Promise<boolean>;
  /** 连接意图与真实内核状态是否一致 */
  isIntentConsistent(): Promise<boolean>;
  /** 扩展进程回写的启动错误（空 = 无错误） */
  startErrorText(): string;
  /** 本次连接是否启用 IPv6 双栈（= 设置页 IPv6 开关，默认开） */
  isIpv6Enabled(): boolean;
  /** Clash API 是否可达 */
  checkClashApiReachable(): Promise<boolean>;
  /** DNS 是否可解析 */
  checkDnsResolvable(): Promise<boolean>;
  /** 客户端侧能否拿到 AAAA；不代表实际出口 IPv6 可用 */
  checkIpv6Resolvable(): Promise<boolean>;
  /** IPv4 出口是否连通（generate_204） */
  checkEgressReachable(): Promise<boolean>;
}

/** 10 项链路探针的真实实现 */
export class OrchestratorHealthProbes implements LinkHealthProbes {
  private view: OrchestratorHealthView;
  private controllerProbe: Promise<boolean> | null = null;

  constructor(view: OrchestratorHealthView) {
    this.view = view;
  }

  /** 同一轮自检共用一次认证探活，避免心跳与 API 两项得出矛盾结论。 */
  private controllerAlive(): Promise<boolean> {
    if (this.controllerProbe === null) {
      this.controllerProbe = this.view.checkClashApiReachable().catch((): boolean => false);
    }
    return this.controllerProbe;
  }

  probeSubscription(): Promise<ProbeOutcome> {
    if (!this.view.hasSubscriptions() || this.view.subsNodeCount() === 0) {
      return Promise.resolve(ProbeOutcome.fail('未加载订阅或订阅内无节点',
        '请到主页「订阅」里刷新', 'refresh-subscription'));
    }
    return Promise.resolve(ProbeOutcome.pass(
      '订阅含 ' + this.view.subsNodeCount() + ' 个节点', '' + this.view.subsNodeCount()));
  }

  probeNode(): Promise<ProbeOutcome> {
    return this.view.checkCurrentNode();
  }

  probeVpnAuth(): Promise<ProbeOutcome> {
    const err = this.view.startErrorText();
    const lower = err.toLowerCase();
    if (lower.indexOf('permission') >= 0 || err.indexOf('授权') >= 0 || /(?:code[=: ]+|错误码[：: ]+)201\b/.test(lower)) {
      return Promise.resolve(ProbeOutcome.fail('VPN 能力授权缺失: ' + err,
        '请在系统弹窗中允许 VPN 连接', 'grant-vpn-permission'));
    }
    if (this.view.isHeartbeatAlive()) {
      return Promise.resolve(ProbeOutcome.pass('VPN 能力已授权（扩展进程心跳存在）'));
    }
    return Promise.resolve(ProbeOutcome.skip('未处于连接态，无法判定 VPN 授权'));
  }

  async probeTun(): Promise<ProbeOutcome> {
    if (!await this.view.isDesiredConnected()) {
      return ProbeOutcome.skip('未请求连接，跳过 TUN 检查');
    }
    const phase = this.view.tunnelHealthPhase();
    if (phase === 'starting' || phase === 'recovering' || phase === 'leak-blocked') {
      return ProbeOutcome.skip('VPN 正在启动或恢复，请稍后再检查 TUN');
    }
    if (phase === 'failed' || phase === 'stopped') {
      return ProbeOutcome.fail('VPN 扩展报告隧道已停止或失败', '请重建 VPN 连接', 'rebuild-tun');
    }
    const alive = this.view.isHeartbeatAlive() || await this.controllerAlive();
    if (alive && phase === 'running') {
      return ProbeOutcome.pass('VPN 扩展报告 TUN 已运行');
    }
    if (alive) { return ProbeOutcome.skip('扩展或内核仍有响应，暂未取得 TUN 运行状态'); }
    return ProbeOutcome.fail('未取得 TUN 运行证据，扩展心跳和控制接口均无响应', '请重建 VPN 连接', 'rebuild-tun');
  }

  async probeCore(): Promise<ProbeOutcome> {
    if (!await this.view.isDesiredConnected()) {
      return ProbeOutcome.skip('未请求连接，跳过内核检查');
    }
    if (this.view.isHeartbeatAlive()) {
      return ProbeOutcome.pass('扩展进程心跳新鲜');
    }
    if (await this.controllerAlive()) {
      return ProbeOutcome.pass('内核控制接口可达（心跳暂未更新）');
    }
    const error = this.view.startErrorText();
    return ProbeOutcome.fail(error.length > 0 ? `内核未就绪：${error}`
      : '扩展心跳与内核控制接口均无响应', '请重建代理连接', 'restart-core');
  }

  async probeClashApi(): Promise<ProbeOutcome> {
    if (!await this.view.isDesiredConnected()) {
      return ProbeOutcome.skip('未请求连接，跳过控制接口检查');
    }
    return await this.controllerAlive() ? ProbeOutcome.pass('Clash API 可达')
      : ProbeOutcome.fail('Clash API 不可达', '请重建代理连接', 'restart-clash-api');
  }

  probeDns(): Promise<ProbeOutcome> {
    if (!this.view.isHeartbeatAlive()) {
      return Promise.resolve(ProbeOutcome.skip('内核未运行，跳过 DNS 检查'));
    }
    return this.view.checkDnsResolvable().then((ok: boolean): ProbeOutcome => {
      if (ok) {
        return ProbeOutcome.pass('DNS 解析正常');
      }
      return ProbeOutcome.fail('DNS 解析失败', '请检查内核 DNS 配置（随修复重建）', 'fix-dns');
    });
  }

  probeIpv4Egress(): Promise<ProbeOutcome> {
    if (!this.view.isHeartbeatAlive()) {
      return Promise.resolve(ProbeOutcome.skip('内核未运行，跳过出口连通检查'));
    }
    return this.view.checkEgressReachable().then((ok: boolean): ProbeOutcome => {
      if (ok) {
        return ProbeOutcome.pass('IPv4 出口连通 (generate_204)');
      }
      return ProbeOutcome.fail('IPv4 出口连通失败', '请检查上层网络或更换节点', 'check-uplink');
    });
  }

  /** AAAA availability only. Fake answers do not establish TUN capture or IPv6 egress. */
  probeIpv6(): Promise<ProbeOutcome> {
    if (!this.view.isIpv6Enabled()) {
      return Promise.resolve(ProbeOutcome.skip('IPv6 双栈已在设置中关闭（设置 → 网络）'));
    }
    if (!this.view.isHeartbeatAlive()) {
      return Promise.resolve(ProbeOutcome.skip('内核未运行，跳过 IPv6 检查'));
    }
    return this.view.checkIpv6Resolvable().then((ok: boolean): ProbeOutcome => {
      if (ok) {
        return ProbeOutcome.pass('IPv6 DNS 可返回 AAAA（不代表出口已验证）');
      }
      return ProbeOutcome.skip('本次未取得 AAAA，IPv6 出口未确认。当前 DNS 模式也可能抑制 AAAA 应答。');
    });
  }

  probeIntentConsistency(): Promise<ProbeOutcome> {
    return this.view.isIntentConsistent().then((ok: boolean): ProbeOutcome => {
      if (ok) {
        return ProbeOutcome.pass('连接意图与真实状态一致');
      }
      return ProbeOutcome.fail('连接意图与真实状态不一致',
        '已尝试自动对齐（以真实内核状态为准）', 'reconcile-intent');
    });
  }
}

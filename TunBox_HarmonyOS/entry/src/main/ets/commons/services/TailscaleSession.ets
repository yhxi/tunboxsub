import { http } from '@kit.NetworkKit';
import { ConnState, ConnectionOrchestrator } from './ConnectionOrchestrator';
import { CoreLogLine, CoreLogStream } from './CoreLogStream';
import { SettingsService } from './SettingsService';
import { TAILSCALE_OUTBOUND, TailscaleRouting } from '../config/TailscaleRouting';

interface DnsAnswer {
  type?: number;
  data?: string;
}

interface DnsReply {
  Status?: number;
  Answer?: DnsAnswer[];
}

export class TailscaleSession {
  private readonly stream = new CoreLogStream((line: CoreLogLine): void => {
    const url = TailscaleRouting.loginUrl(line.text);
    if (url.length > 0 && this.current()) { this.onLogin(url); }
  });
  private config: number = -1;
  private revision: number = 0;
  private readonly orchestrator: ConnectionOrchestrator = ConnectionOrchestrator.instance();

  private readonly onLogin: (url: string) => void;

  constructor(onLogin: (url: string) => void) {
    this.onLogin = onLogin;
  }

  current(): boolean {
    return this.config >= 0 && this.config === this.orchestrator.kernelConfigSeq()
      && this.orchestrator.state === ConnState.CONNECTED;
  }

  close(): void {
    this.revision++;
    this.config = -1;
    this.stream.close();
    this.stream.clear();
  }

  async check(host: string): Promise<string> {
    if (this.orchestrator.currentProxyMode() !== 'rule') { return '请切换到「规则」模式后再检查。'; }
    const settings = await SettingsService.load();
    if (!settings.tailscaleEnabled) { return '请先启用并应用 Tailscale。'; }
    const suffix = TailscaleRouting.normalizeSuffix(settings.tailscaleSuffix);
    if (host.length > 0 && (!TailscaleRouting.validSuffix(suffix) || !host.endsWith('.' + suffix)
      || !/^[a-z0-9.-]{1,253}$/.test(host))) { return '请输入该私有网络中的完整设备域名。'; }
    const revision = ++this.revision;
    const api = await this.orchestrator.activeTunnelLatencyApi(await SettingsService.loadSnapshot());
    if (revision !== this.revision) { return ''; }
    if (api === null) { return '请先连接 TunboxSub VPN。'; }
    this.config = this.orchestrator.kernelConfigSeq();
    if (this.stream.phase() !== 'open') {
      this.stream.connect(api.currentPort(), api.currentSecret(), 'info');
      for (let attempt = 0; attempt < 25 && this.stream.phase() === 'connecting'; attempt++) {
        await new Promise<void>((resolve: () => void): void => { setTimeout(resolve, 120); });
        if (revision !== this.revision) { return ''; }
      }
    }
    if (this.stream.phase() !== 'open') { return '暂时无法连接 VPN 内核，请重试。'; }
    if (host.length === 0) {
      // Kick the lazy outbound through its authenticated controller. This is a Tailscale-internal IP.
      await api.testLatencyDetailed(TAILSCALE_OUTBOUND, 'http://100.100.100.100/', 12000);
      return revision === this.revision && this.current() ? '若尚未授权，请打开出现的登录链接。已授权时，可检查一台设备的 MagicDNS。' : '';
    }
    const request = http.createHttp();
    try {
      const reply = await request.request('http://127.0.0.1:' + api.currentPort()
        + '/dns/query?type=A&name=' + encodeURIComponent(host), {
        method: http.RequestMethod.GET, expectDataType: http.HttpDataType.STRING,
        header: { 'Authorization': 'Bearer ' + api.currentSecret() },
        usingProxy: false, connectTimeout: 3000, readTimeout: 14000
      });
      if (!this.current() || revision !== this.revision) { return ''; }
      if (reply.responseCode === 200 && typeof reply.result === 'string') {
        const result = JSON.parse(reply.result) as DnsReply;
        const addresses = (result.Answer ?? []).filter((answer: DnsAnswer): boolean =>
          answer.type === 1 && typeof answer.data === 'string').map((answer: DnsAnswer): string => answer.data ?? '');
        if (result.Status === 0 && addresses.length > 0) { return 'MagicDNS 已解析 · ' + addresses.join('、'); }
      }
      return '未解析到设备。请核对名称、Tailnet 后缀和该网络的 MagicDNS 设置。';
    } catch (_error) {
      return revision === this.revision && this.current() ? 'MagicDNS 未响应，请确认已授权并重试。' : '';
    } finally {
      request.destroy();
    }
  }
}

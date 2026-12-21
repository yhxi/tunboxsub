import { ClashApiService, ConnectionEntry } from './ClashApiService';
import { http } from '@kit.NetworkKit';
import { ConnState, ConnectionOrchestrator } from './ConnectionOrchestrator';
import { CoreLogLine, CoreLogStream } from './CoreLogStream';
import { SettingsService } from './SettingsService';
import { TailscaleEvidence } from './TailscaleEvidence';
import { TAILSCALE_OUTBOUND, TailscaleRouting } from '../config/TailscaleRouting';

interface DnsAnswer {
  type?: number;
  data?: string;
}

interface DnsReply {
  Status?: number;
  Answer?: DnsAnswer[];
}

export class TailscaleDevice {
  name: string = '';
  ips: string[] = [];
  online: boolean = false;
}

class TailscaleBackendStatus {
  state: string = '';
  authUrl?: string;
  devices?: TailscaleDevice[];
}

export class TailscaleObservation {
  reachable: boolean = false;
  detail: string = '';
  verifiedHost: string = '';
  observedAt: number = 0;
  invalidatedAt: number = 0;
  backend: TailscaleBackendStatus | null = null;
}

export class TailscaleSession {
  static isTailnetIPv4(address: string): boolean {
    const parts = address.split('.');
    if (parts.length !== 4 || !parts.every((part: string): boolean =>
      /^\d{1,3}$/.test(part) && Number(part) <= 255)) { return false; }
    const block = Number(parts[1]);
    return parts[0] === '100' && block >= 64 && block <= 127
      && address !== '100.100.100.100';
  }

  private readonly stream = new CoreLogStream((line: CoreLogLine): void => {
    const url = TailscaleRouting.loginUrl(line.text);
    if (url.length > 0 && this.current()) { this.onLogin(url); }
  });
  private config: number = -1;
  private revision: number = 0;
  private readonly orchestrator: ConnectionOrchestrator = ConnectionOrchestrator.instance();

  private readonly onLogin: (url: string) => void;
  private readonly onVerified: (host: string, detail: string) => void;

  constructor(onLogin: (url: string) => void, onVerified: (host: string, detail: string) => void) {
    this.onLogin = onLogin;
    this.onVerified = onVerified;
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
    if (!await this.monitor(api, revision)) {
      return revision === this.revision ? '暂时无法连接 VPN 内核，请重试。' : '';
    }
    if (host.length === 0) {
      // Kick the lazy outbound through its authenticated controller. This is a Tailscale-internal IP.
      await api.testLatencyDetailed(TAILSCALE_OUTBOUND, 'http://100.100.100.100/', 12000);
      return revision === this.revision && this.current() ? '可检查 MagicDNS，或打开内网服务验证连接。' : '';
    }
    const addresses = await this.queryMagicDns(api, host);
    if (!this.current() || revision !== this.revision) { return ''; }
    if (addresses.length > 0) {
      this.onVerified(host, 'MagicDNS 已解析 · ' + addresses.join('、'));
      return 'MagicDNS 已解析 · ' + addresses.join('、');
    }
    return '未解析到设备。请核对名称、Tailnet 后缀和该网络的 MagicDNS 设置。';
  }

  async observe(suffix: string, preferredHost: string, cacheDir: string): Promise<TailscaleObservation> {
    const output = new TailscaleObservation();
    const revision = ++this.revision;
    const snapshot = await SettingsService.loadSnapshot();
    const api = await this.orchestrator.activeTunnelLatencyApi(snapshot);
    if (api === null || revision !== this.revision) { return output; }
    const config = this.orchestrator.kernelConfigSeq();
    if (this.orchestrator.state !== ConnState.CONNECTED || this.orchestrator.currentProxyMode() !== 'rule') {
      return output;
    }
    const backend = await this.backendStatus(api);
    if (revision !== this.revision || config !== this.orchestrator.kernelConfigSeq()
      || this.orchestrator.state !== ConnState.CONNECTED || this.orchestrator.currentProxyMode() !== 'rule') {
      return output;
    }
    if (backend !== null) {
      this.config = config;
      output.backend = backend;
      return output;
    }
    const evidence = TailscaleEvidence.read(cacheDir, api.currentPort(), snapshot.startedAt);
    if (evidence !== null) {
      if (evidence.connected) {
        output.reachable = true;
        output.observedAt = evidence.at;
        output.detail = '本次 VPN 已验证内网访问';
        return output;
      }
      output.invalidatedAt = evidence.at;
    }
    const connections = await api.listConnections([TAILSCALE_OUTBOUND]);
    if (revision !== this.revision || config !== this.orchestrator.kernelConfigSeq()
      || this.orchestrator.state !== ConnState.CONNECTED || this.orchestrator.currentProxyMode() !== 'rule') {
      return output;
    }
    const connection = connections?.find((entry: ConnectionEntry): boolean =>
      entry.network.toLowerCase() === 'tcp' && entry.download > 0 && entry.chains.includes(TAILSCALE_OUTBOUND)
      && entry.host !== '100.100.100.100' && entry.host.toLowerCase() !== 'fd7a:115c:a1e0::53');
    if (connection !== undefined) {
      output.reachable = true;
      output.observedAt = Date.now();
      output.detail = '已验证内网连接';
      if (TailscaleRouting.validSuffix(suffix) && connection.host.toLowerCase().endsWith('.' + suffix)) {
        output.verifiedHost = connection.host.toLowerCase();
      }
      return output;
    }
    if (!TailscaleRouting.validSuffix(suffix) || !await this.monitor(api, revision)) { return output; }
    if (!preferredHost.endsWith('.' + suffix)) { return output; }
    const host = preferredHost;
    const addresses = await this.queryMagicDns(api, host);
    if (this.current() && revision === this.revision && addresses.length > 0) {
      output.reachable = true;
      output.observedAt = Date.now();
      output.detail = 'MagicDNS 已解析 · ' + addresses.join('、');
      output.verifiedHost = host;
    }
    return output;
  }

  private async backendStatus(api: ClashApiService): Promise<TailscaleBackendStatus | null> {
    const request = http.createHttp();
    try {
      const reply = await request.request('http://127.0.0.1:' + api.currentPort() + '/tunbox/tailscale/status', {
        method: http.RequestMethod.GET, expectDataType: http.HttpDataType.STRING,
        header: { 'Authorization': 'Bearer ' + api.currentSecret() },
        usingProxy: false, usingCache: false, connectTimeout: 2000, readTimeout: 5500
      });
      if (reply.responseCode !== 200 || typeof reply.result !== 'string') { return null; }
      const status = JSON.parse(reply.result) as TailscaleBackendStatus;
      if (!['running', 'needs-login', 'needs-approval', 'connecting'].includes(status.state)) { return null; }
      if (status.state === 'needs-login') {
        const url = status.authUrl ?? '';
        status.authUrl = /^https:\/\/login\.tailscale\.com\/a\/[A-Za-z0-9_-]{6,128}$/.test(url) ? url : '';
      }
      if (status.state === 'running' && Array.isArray(status.devices)) {
        status.devices = status.devices.filter((device: TailscaleDevice): boolean =>
          /^[a-z0-9-]{1,63}$/.test(device.name) && typeof device.online === 'boolean' &&
          Array.isArray(device.ips) && device.ips.length > 0 &&
          device.ips.every((ip: string): boolean => typeof ip === 'string' && /^[a-fA-F0-9:.]{3,45}$/.test(ip)));
      } else {
        status.devices = [];
      }
      return status;
    } catch (_error) {
      return null;
    } finally {
      request.destroy();
    }
  }

  private async monitor(api: ClashApiService, revision: number): Promise<boolean> {
    const config = this.orchestrator.kernelConfigSeq();
    if (this.config !== config || this.stream.phase() !== 'open') {
      this.config = config;
      this.stream.connect(api.currentPort(), api.currentSecret(), 'info');
      for (let attempt = 0; attempt < 25 && this.stream.phase() === 'connecting'; attempt++) {
        await new Promise<void>((resolve: () => void): void => { setTimeout(resolve, 120); });
        if (revision !== this.revision) { return false; }
      }
    }
    return this.current() && revision === this.revision && this.stream.phase() === 'open';
  }

  private async queryMagicDns(api: ClashApiService, host: string): Promise<string[]> {
    const request = http.createHttp();
    try {
      const reply = await request.request('http://127.0.0.1:' + api.currentPort()
        + '/dns/query?type=A&name=' + encodeURIComponent(host), {
        method: http.RequestMethod.GET, expectDataType: http.HttpDataType.STRING,
        header: { 'Authorization': 'Bearer ' + api.currentSecret() },
        usingProxy: false, usingCache: false, connectTimeout: 3000, readTimeout: 14000
      });
      if (reply.responseCode !== 200 || typeof reply.result !== 'string') { return []; }
      const result = JSON.parse(reply.result) as DnsReply;
      if (result.Status !== 0 || !Array.isArray(result.Answer)) { return []; }
      return result.Answer.filter((answer: DnsAnswer): boolean =>
        answer.type === 1 && TailscaleSession.isTailnetIPv4(answer.data ?? ''))
        .map((answer: DnsAnswer): string => answer.data ?? '');
    } catch (_error) {
      return [];
    } finally {
      request.destroy();
    }
  }
}

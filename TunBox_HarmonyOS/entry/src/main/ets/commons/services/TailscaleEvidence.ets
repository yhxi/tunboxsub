import { fileIo as fs } from '@kit.CoreFileKit';
import { TAILSCALE_OUTBOUND, TailscaleRouting } from '../config/TailscaleRouting';
import { CoreLogLine, CoreLogStream } from './CoreLogStream';
import { privateFs } from './PrivateFileStore';
import { parseRouteLog } from './RouteLogRecord';
import { TailscaleBackend, TailscaleBackendStatus } from './TailscaleBackend';

const START_RETRY_MS = 15000;

export class TailscaleEvidenceRecord {
  at: number = 0;
  connected: boolean = false;
}

/** Retains only the latest connection outcome across UI and VPN processes. */
export class TailscaleEvidence {
  private dir: string = '';
  private port: number = 0;
  private secret: string = '';
  private connected: boolean = false;
  private lastWrite: number = 0;
  private generation: number = 0;
  private startingBackend: boolean = false;
  private backendStarted: boolean = false;
  private nextStartAt: number = 0;
  private readonly stream: CoreLogStream = new CoreLogStream((line: CoreLogLine): void => {
    if (TailscaleRouting.loginUrl(line.text).length > 0) {
      this.publish(false);
      return;
    }
    const route = parseRouteLog(line.text, Date.now());
    if (route === null || route.failed || route.network !== 'TCP' || route.route !== TAILSCALE_OUTBOUND
      || route.destination.startsWith('100.100.100.100:')
      || route.destination.toLowerCase().startsWith('[fd7a:115c:a1e0::53]:')) { return; }
    this.publish(true);
  });

  private static path(dir: string, port: number): string {
    return dir + '/tailscale-evidence-' + port + '.json';
  }

  static read(dir: string, port: number, startedAt: number): TailscaleEvidenceRecord | null {
    if (dir.length === 0 || port <= 0 || startedAt <= 0) { return null; }
    const data = privateFs.readCapped(TailscaleEvidence.path(dir, port), 256);
    try {
      const record = JSON.parse(data.text) as TailscaleEvidenceRecord;
      return typeof record.at === 'number' && record.at >= startedAt && record.at <= Date.now()
        && typeof record.connected === 'boolean' ? record : null;
    } catch (_error) {
      return null;
    }
  }

  start(dir: string, config: Record<string, Object> | null): void {
    if (dir.length === 0 || config === null || config['mode'] !== 'rule') { return; }
    const proxies = config['proxies'];
    const bind = config['external-controller'];
    const secret = config['secret'];
    if (!Array.isArray(proxies) || typeof bind !== 'string' || typeof secret !== 'string' || secret.length === 0) {
      return;
    }
    const port = /^127\.0\.0\.1:(\d{1,5})$/.exec(bind);
    if (port === null || Number(port[1]) <= 0 || Number(port[1]) > 65535) { return; }
    const embedded = (proxies as Object[]).some((value: Object): boolean => {
      if (value === null || typeof value !== 'object') { return false; }
      const item = value as Record<string, Object>;
      return item['name'] === TAILSCALE_OUTBOUND && item['type'] === 'tailscale';
    });
    if (!embedded) { return; }
    this.dir = dir;
    this.port = Number(port[1]);
    this.secret = secret;
    this.publish(false);
    this.ensureConnected();
  }

  ensureConnected(): void {
    const phase = this.stream.phase();
    if (this.port > 0 && phase !== 'open' && phase !== 'connecting') {
      this.stream.connect(this.port, this.secret, 'info');
    }
    this.startBackend();
  }

  private startBackend(): void {
    if (this.port === 0 || this.backendStarted || this.startingBackend || Date.now() < this.nextStartAt) { return; }
    this.startingBackend = true;
    const generation = this.generation;
    // The authenticated status request starts the lazy outbound without dialing another Tailnet device.
    TailscaleBackend.read(this.port, this.secret).then((status: TailscaleBackendStatus | null): void => {
      if (generation === this.generation && status !== null) { this.backendStarted = true; }
    }).finally((): void => {
      if (generation === this.generation) {
        this.startingBackend = false;
        this.nextStartAt = Date.now() + START_RETRY_MS;
      }
    });
  }

  stop(): void {
    this.generation++;
    this.startingBackend = false;
    this.backendStarted = false;
    this.nextStartAt = 0;
    this.stream.close();
    if (this.port > 0) { this.publish(false); }
    this.port = 0;
    this.secret = '';
    this.dir = '';
    this.lastWrite = 0;
  }

  private publish(connected: boolean): void {
    if (this.port <= 0) { return; }
    const at = Date.now();
    if (connected && this.connected && at - this.lastWrite < 5000) { return; }
    const path = TailscaleEvidence.path(this.dir, this.port);
    const tmp = path + '.tmp';
    try {
      privateFs.writePrivate(tmp, JSON.stringify({ at: at, connected: connected }));
      fs.renameSync(tmp, path);
      this.connected = connected;
      this.lastWrite = at;
    } catch (_error) {
      // Status evidence is optional and cannot affect VPN operation.
    } finally {
      privateFs.remove(tmp);
    }
  }
}

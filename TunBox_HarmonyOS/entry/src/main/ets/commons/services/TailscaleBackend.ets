import { http } from '@kit.NetworkKit';

export class TailscaleDevice {
  name: string = '';
  ips: string[] = [];
  online: boolean = false;
}

export class TailscaleBackendStatus {
  state: string = '';
  authUrl?: string;
  devices?: TailscaleDevice[];
}

export class TailscaleBackend {
  static async read(port: number, secret: string): Promise<TailscaleBackendStatus | null> {
    if (port <= 0 || port > 65535 || secret.length === 0) { return null; }
    let request: http.HttpRequest | null = null;
    try {
      request = http.createHttp();
      const reply = await request.request('http://127.0.0.1:' + port + '/tunbox/tailscale/status', {
        method: http.RequestMethod.GET, expectDataType: http.HttpDataType.STRING,
        header: { 'Authorization': 'Bearer ' + secret },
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
      request?.destroy();
    }
  }
}

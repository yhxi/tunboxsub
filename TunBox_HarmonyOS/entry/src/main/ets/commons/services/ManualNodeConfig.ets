import { SubConverter } from '../tunbox/SubConverter';

export const MANUAL_NODE_TYPES: string[] = ['vless', 'vmess', 'socks5', 'ss', 'trojan', 'hysteria2', 'http'];

export class ManualNodeDraft {
  type: string = 'vless';
  name: string = '';
  server: string = '';
  port: string = '';
  uuid: string = '';
  username: string = '';
  password: string = '';
  cipher: string = 'chacha20-ietf-poly1305';
  tls: boolean = false;
  serverName: string = '';
  network: string = 'tcp';
  wsPath: string = '';
  wsHost: string = '';
  realityKey: string = '';
  shortId: string = '';
  flow: string = '';
}

export class ManualNodeConfig {
  static fromLink(input: string): Record<string, Object> {
    const link = input.trim();
    if (!/^[a-z][a-z0-9+.-]*:\/\/\S+$/i.test(link) || link.length > 65536) {
      throw new Error('请粘贴一条完整的节点链接');
    }
    const nodes = JSON.parse(SubConverter.convertToJson(link)) as Record<string, Object>[];
    if (nodes.length !== 1 || typeof nodes[0]['server'] !== 'string') {
      throw new Error('无法识别这个节点链接，请检查协议或链接格式');
    }
    return nodes[0];
  }

  static fromDraft(draft: ManualNodeDraft): Record<string, Object> {
    if (!MANUAL_NODE_TYPES.includes(draft.type)) { throw new Error('请选择节点协议'); }
    const server = draft.server.trim();
    const portText = draft.port.trim();
    const port = Number(portText);
    if (server.length === 0 || /[\/\s]/.test(server) || !/^\d{1,5}$/.test(portText) || port < 1 || port > 65535) {
      throw new Error('请填写有效的服务器地址和端口');
    }
    const name = draft.name.trim() || server;
    const proxy: Record<string, Object> = {};
    proxy['name'] = name;
    proxy['type'] = draft.type;
    proxy['server'] = server;
    proxy['port'] = port;
    if (draft.type === 'vless' || draft.type === 'vmess') {
      const uuid = draft.uuid.trim();
      if (!/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(uuid)) { throw new Error('请填写有效的 UUID'); }
      proxy['uuid'] = uuid;
      if (draft.type === 'vmess') {
        proxy['alterId'] = 0;
        proxy['cipher'] = 'auto';
      } else if (draft.flow.trim().length > 0) {
        proxy['flow'] = draft.flow.trim();
      }
    } else if (draft.type === 'socks5' || draft.type === 'http') {
      const username = draft.username.trim();
      if (username.length === 0 && draft.password.length > 0) { throw new Error('使用密码时请填写用户名'); }
      if (username.length > 0) {
        proxy['username'] = username;
        proxy['password'] = draft.password;
      }
    } else {
      if (draft.password.length === 0) { throw new Error('请填写节点密码'); }
      proxy['password'] = draft.password;
      if (draft.type === 'ss') {
        if (draft.cipher.trim().length === 0) { throw new Error('请填写加密方式'); }
        proxy['cipher'] = draft.cipher.trim();
      }
    }

    const realityKey = draft.type === 'vless' ? draft.realityKey.trim() : '';
    const serverName = draft.serverName.trim();
    if (realityKey.length > 0) {
      if (serverName.length === 0) { throw new Error('REALITY 节点需要填写 SNI'); }
      const opts: Record<string, Object> = { 'public-key': realityKey };
      if (draft.shortId.trim().length > 0) { opts['short-id'] = draft.shortId.trim(); }
      proxy['reality-opts'] = opts;
      proxy['client-fingerprint'] = 'chrome';
    }
    if (draft.type !== 'ss') {
      if (draft.tls || realityKey.length > 0) { proxy['tls'] = true; }
      if (serverName.length > 0 && draft.type !== 'socks5') {
        proxy[draft.type === 'vless' || draft.type === 'vmess' ? 'servername' : 'sni'] = serverName;
      }
    }
    if (draft.network === 'ws' && ['vless', 'vmess', 'trojan'].includes(draft.type)) {
      const headers: Record<string, Object> = {};
      if (draft.wsHost.trim().length > 0) { headers['Host'] = draft.wsHost.trim(); }
      const opts: Record<string, Object> = {};
      opts['path'] = draft.wsPath.trim() || '/';
      opts['headers'] = headers;
      proxy['network'] = 'ws';
      proxy['ws-opts'] = opts;
    }
    return proxy;
  }

  static profile(proxy: Record<string, Object>): string {
    const name = typeof proxy['name'] === 'string' ? proxy['name'] as string : '';
    if (name.length === 0 || ['DIRECT', 'REJECT', 'REJECT-DROP', 'PASS', 'COMPATIBLE', 'GLOBAL'].includes(name)) {
      throw new Error('请使用有效的节点名称');
    }
    const group = name === 'PROXY' ? '手动代理' : 'PROXY';
    return 'proxies:\n  - ' + JSON.stringify(proxy)
      + '\nproxy-groups:\n  - name: ' + JSON.stringify(group) + '\n    type: select\n    proxies:\n      - ' + JSON.stringify(name)
      + '\nrules:\n  - ' + JSON.stringify('MATCH,' + group) + '\n';
  }
}

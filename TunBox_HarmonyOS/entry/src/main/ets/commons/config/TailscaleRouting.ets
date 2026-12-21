import { coreBridge } from '../../core/CoreBridge';

export const TAILSCALE_OUTBOUND = '__tunbox_tailscale';

export class TailscaleRouting {
  static normalizeSuffix(value: string): string {
    return value.trim().toLowerCase().replace(/^\.+|\.+$/g, '');
  }

  static validSuffix(value: string): boolean {
    return /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.ts\.net$/.test(value);
  }

  static loginUrl(message: string): string {
    // Only accept the official login origin, and only the reserved outbound's log messages.
    if (!message.startsWith('[Tailscale](' + TAILSCALE_OUTBOUND + ')')) { return ''; }
    const match = /(?:^|\s)(https:\/\/login\.tailscale\.com\/a\/[A-Za-z0-9_-]{6,128})(?=$|[\s)])/u.exec(message);
    return match === null ? '' : match[1];
  }

  private static map(value: Object): Record<string, Object> {
    if (typeof value === 'object' && value !== null && !Array.isArray(value)) {
      return value as Record<string, Object>;
    }
    return {} as Record<string, Object>;
  }

  static apply(raw: Record<string, Object>, stateDir: string, suffix: string, ipv6: boolean): boolean {
    if (stateDir.length === 0) { return false; }
    const proxies = Array.isArray(raw['proxies']) ? raw['proxies'] as Object[] : [];
    const groups = Array.isArray(raw['proxy-groups']) ? raw['proxy-groups'] as Object[] : [];
    if (proxies.concat(groups).some((entry: Object): boolean => TailscaleRouting.map(entry)['name'] === TAILSCALE_OUTBOUND)) {
      // Preserve the subscription's original config if it already occupies the reserved name.
      return false;
    }

    const outbound: Record<string, Object> = {};
    outbound['name'] = TAILSCALE_OUTBOUND;
    outbound['type'] = 'tailscale';
    outbound['hostname'] = 'tunboxsub';
    outbound['state-dir'] = stateDir;
    outbound['udp'] = true;
    raw['proxies'] = proxies.concat([outbound]);
    // Mihomo uses the filter before constructing health checks for an include-all group.
    // Keep the private outbound out of those automatically populated public groups.
    for (const entry of groups) {
      const group = TailscaleRouting.map(entry);
      if (group['include-all'] === true || group['include-all-proxies'] === true) {
        const filter = typeof group['filter'] === 'string' ? group['filter'] as string : '';
        const gate = '^(?!' + TAILSCALE_OUTBOUND + '$)';
        const separator = String.fromCharCode(96);
        group['filter'] = filter.length === 0 ? gate : filter.split(separator)
          .map((part: string): string => gate + '(?s:.*?)(?:' + part + ')').join(separator);
      }
    }
    const localRules: string[] = ['IP-CIDR,100.64.0.0/10,' + TAILSCALE_OUTBOUND + ',no-resolve'];
    if (ipv6) { localRules.push('IP-CIDR6,fd7a:115c:a1e0::/48,' + TAILSCALE_OUTBOUND + ',no-resolve'); }

    if (TailscaleRouting.validSuffix(suffix)) {
      localRules.unshift('DOMAIN-SUFFIX,' + suffix + ',' + TAILSCALE_OUTBOUND);
      const dns = TailscaleRouting.map(raw['dns']);
      if (dns['enable'] === true) {
        const domain = '+.' + suffix;
        const source = TailscaleRouting.map(dns['nameserver-policy']);
        const policy: Record<string, Object> = {};
        policy[domain] = ['tailscale://' + TAILSCALE_OUTBOUND];
        for (const key of Object.keys(source)) {
          if (key !== domain) { policy[key] = source[key]; }
        }
        dns['nameserver-policy'] = policy;
        const filter = Array.isArray(dns['fake-ip-filter']) ? dns['fake-ip-filter'] as Object[] : [];
        if (dns['fake-ip-filter-mode'] === 'rule') {
          dns['fake-ip-filter'] = ['DOMAIN-SUFFIX,' + suffix + ',real-ip', ...filter];
        } else if (dns['fake-ip-filter-mode'] !== 'whitelist') {
          dns['fake-ip-filter'] = [domain, ...filter];
        }
        raw['dns'] = dns;
      }
    }
    const rules = Array.isArray(raw['rules']) ? raw['rules'] as Object[] : [];
    raw['rules'] = (localRules as Object[]).concat(rules);
    return true;
  }

  static async append(yaml: string, stateDir: string, suffix: string, ipv6: boolean): Promise<string> {
    const raw = await coreBridge.decodeYaml(yaml);
    if (raw === null || !TailscaleRouting.apply(raw, stateDir, suffix, ipv6)) { return yaml; }
    return JSON.stringify(raw);
  }
}

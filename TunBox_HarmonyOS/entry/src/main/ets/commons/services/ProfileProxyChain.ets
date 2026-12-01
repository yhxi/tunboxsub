/** A two-hop route applied to the current subscription's runtime configuration. */
const CHAIN_EXIT_SUFFIX = ' · 链式出口';

export class ProxyChainPreset {
  entrySource: string = '';
  entry: string = '';
  exitSource: string = '';
  exit: string = '';

  key(): string { return JSON.stringify([this.entrySource, this.entry, this.exitSource, this.exit]); }

  forProfile(id: string): ProfileProxyChain {
    const chain = new ProfileProxyChain();
    chain.enabled = true;
    chain.entry = this.entry;
    chain.exit = this.exit;
    chain.entryProfileId = this.entrySource === id ? '' : this.entrySource;
    chain.exitProfileId = this.exitSource === id ? '' : this.exitSource;
    return chain;
  }

  static read(text: string): ProxyChainPreset[] {
    const presets: ProxyChainPreset[] = [];
    if (text.length === 0) { return presets; }
    try {
      const values = JSON.parse(text) as Object;
      if (!Array.isArray(values)) { return presets; }
      const seen = new Set<string>();
      for (const value of values as Object[]) {
        if (value === null || typeof value !== 'object') { continue; }
        const data = value as Record<string, Object>;
        if (typeof data['entrySource'] !== 'string' || typeof data['exitSource'] !== 'string'
          || typeof data['entry'] !== 'string' || typeof data['exit'] !== 'string') { continue; }
        const item = new ProxyChainPreset();
        item.entrySource = data['entrySource'] as string;
        item.exitSource = data['exitSource'] as string;
        item.entry = data['entry'] as string;
        item.exit = data['exit'] as string;
        if (!item.entrySource || !item.exitSource || !item.entry || !item.exit
          || (item.entrySource === item.exitSource && item.entry === item.exit) || seen.has(item.key())) { continue; }
        seen.add(item.key());
        presets.push(item);
      }
    } catch (_error) {}
    return presets;
  }
}

export class ProfileProxyChain {
  entry: string = '';
  entryProfileId: string = '';
  exit: string = '';
  exitProfileId: string = '';
  enabled: boolean = false;
  externalEntry: Record<string, Object> | null = null;
  externalExit: Record<string, Object> | null = null;

  kernelExit(): string {
    return this.exitProfileId.length > 0 ? this.exit + CHAIN_EXIT_SUFFIX : this.exit;
  }

  static exitLabel(name: string): string {
    return name.endsWith(CHAIN_EXIT_SUFFIX) ? name.slice(0, -CHAIN_EXIT_SUFFIX.length) : name;
  }

  static endpoints(config: Record<string, Object>): Record<string, Object>[] {
    const raw = config['proxies'];
    const endpoints: Record<string, Object>[] = [];
    if (!Array.isArray(raw)) { return endpoints; }
    for (const value of raw as Object[]) {
      if (value === null || typeof value !== 'object') { continue; }
      const proxy = value as Record<string, Object>;
      const name = proxy['name'];
      const type = proxy['type'];
      const dialer = proxy['dialer-proxy'];
      if (typeof name !== 'string' || name.trim().length === 0 || typeof type !== 'string') { continue; }
      if (['direct', 'reject', 'reject-drop', 'pass', 'compatible'].includes(type.toLowerCase())
        || (typeof dialer === 'string' && dialer.trim().length > 0)) { continue; }
      endpoints.push(proxy);
    }
    return endpoints;
  }

  static choices(config: Record<string, Object>): string[] {
    const names = ProfileProxyChain.endpoints(config).map((node: Record<string, Object>): string =>
      node['name'] as string);
    return Array.from(new Set<string>(names));
  }

  private static namedCopy(node: Record<string, Object>, name: string): Record<string, Object> {
    const copy: Record<string, Object> = {};
    for (const key of Object.keys(node)) { copy[key] = node[key]; }
    copy['name'] = name;
    return copy;
  }

  apply(config: Record<string, Object>): string {
    if (!this.enabled) { return ''; }
    if (this.entry.length === 0 || this.exit.length === 0) { return '请选择链式代理的入口和出口'; }
    if (this.entry === this.exit && this.entryProfileId === this.exitProfileId) {
      return '链式代理的入口和出口必须是不同节点';
    }
    const nodes = ProfileProxyChain.endpoints(config);
    const entry = this.entryProfileId.length > 0 ? this.externalEntry
      : nodes.find((node: Record<string, Object>): boolean => node['name'] === this.entry) ?? null;
    const exit = this.exitProfileId.length > 0 ? this.externalExit
      : nodes.find((node: Record<string, Object>): boolean => node['name'] === this.exit) ?? null;
    if (entry === null || exit === null) {
      return '链式代理节点不可用，请在设置中重新选择入口和出口';
    }
    const entryName = this.entryProfileId.length > 0 ? this.entry + ' · 链式入口' : this.entry;
    const exitName = this.kernelExit();
    const original = Array.isArray(config['proxies']) ? config['proxies'] as Object[] : [];
    const groups = Array.isArray(config['proxy-groups']) ? config['proxy-groups'] as Object[] : [];
    const used = original.concat(groups).map((item: Object): Object =>
      item !== null && typeof item === 'object' ? (item as Record<string, Object>)['name'] : '');
    if ((this.entryProfileId.length > 0 && used.includes(entryName))
      || (this.exitProfileId.length > 0 && used.includes(exitName))) {
      return '当前配置中已有同名链式节点，请更换节点';
    }
    if (this.entryProfileId.length > 0) {
      original.push(ProfileProxyChain.namedCopy(entry, entryName));
    }
    if (this.exitProfileId.length > 0) {
      const copy = ProfileProxyChain.namedCopy(exit, exitName);
      copy['dialer-proxy'] = entryName;
      original.push(copy);
      const primary = groups.find((item: Object): boolean => {
        if (item === null || typeof item !== 'object') { return false; }
        const group = item as Record<string, Object>;
        return group['type'] === 'select' && group['name'] !== 'GLOBAL';
      }) as Record<string, Object> | undefined;
      if (primary !== undefined) {
        const members = Array.isArray(primary['proxies']) ? primary['proxies'] as Object[] : [];
        primary['proxies'] = members.concat([exitName]);
      }
    } else {
      exit['dialer-proxy'] = entryName;
    }
    config['proxies'] = original;
    return '';
  }
}

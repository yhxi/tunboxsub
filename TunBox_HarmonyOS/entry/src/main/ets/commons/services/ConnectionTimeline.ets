import { fileIo as fs } from '@kit.CoreFileKit';
import { AppLogger } from '../utils/AppLogger';

export class ConnectionTimelineEntry {
  at: number;
  label: string;

  constructor(at: number, label: string) {
    this.at = at;
    this.label = label;
  }
}

export class ConnectionTimeline {
  static record(event: string): void { AppLogger.info('ConnectionTimeline', event); }

  static parse(lines: string[]): ConnectionTimelineEntry[] {
    const entries = new Map<string, ConnectionTimelineEntry>();
    for (const line of lines) {
      const at = Date.parse(line.substring(0, 24));
      if (!Number.isFinite(at)) { continue; }
      let label = '';
      if (line.includes(' ConnectionTimeline: exit-failed')) { label = '出口连续验证失败'; }
      else if (line.includes(' ConnectionTimeline: exit-recovered')) { label = '出口验证恢复'; }
      else if (line.includes(' ConnectionTimeline: backup-active')) { label = '主节点探测失败，已切换到备用节点'; }
      else if (line.includes(' ConnectionTimeline: primary-restored')) { label = '已切回主节点'; }
      else if (line.includes(' ConnectionTimeline: backup-switch-failed')) { label = '切换主备节点未完成'; }
      else if (line.includes('[reconnect] network lost;')) { label = '手机网络断开'; }
      else if (/\[reconnect\] net change gen=\d+ none -> (?:wifi|cellular|ethernet)\b/.test(line)) {
        label = '手机网络恢复';
      } else if (line.includes(' runtime unresponsive: lease ')) { label = 'VPN 无响应，开始自检'; }
      else if (line.includes(' ConnectionOrchestrator: connected to node ')) { label = 'VPN 已建立'; }
      else if (line.includes(' LatencyProbe: latency probe failed ') && line.includes('kind=timeout')) {
        label = '节点测速超时';
      }
      if (label.length > 0) {
        entries.set(at + ':' + label, new ConnectionTimelineEntry(at, label));
      }
    }
    const sorted = Array.from(entries.values()).sort((a: ConnectionTimelineEntry,
      b: ConnectionTimelineEntry): number => b.at - a.at);
    return sorted.filter((row: ConnectionTimelineEntry, index: number): boolean => index === 0
      || row.label !== sorted[index - 1].label || sorted[index - 1].at - row.at > 15000).slice(0, 50);
  }

  static async load(context: Context): Promise<ConnectionTimelineEntry[]> {
    const lines = AppLogger.dump();
    for (const name of ['app.log.2', 'app.log.1', 'app.log']) {
      try {
        const path = context.filesDir + '/diagnostics/' + name;
        const size = (await fs.stat(path)).size;
        if (size <= 0 || size > 2 * 1024 * 1024) { continue; }
        const content = await fs.readText(path, { length: size });
        for (const line of content.split('\n')) { lines.push(line); }
      } catch (_error) { /* A rotated or missing file is optional. */ }
    }
    return ConnectionTimeline.parse(lines);
  }
}

import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { taskpool, util } from '@kit.ArkTS';
import deviceInfo from '@ohos.deviceInfo';
import { AppLogger, LogRedactor } from '../utils/AppLogger';
import { AppInfo } from '../utils/AppInfo';
import { PersistentLogStore } from './PersistentLogStore';
import { DiagnosticDateRange, filterDiagnosticLines } from './DiagnosticDateRange';

/** Only an explicit allowlist: never export YAML, preference stores or node credentials. */
@Concurrent
export function writeDiagnosticReport(filesDir: string, cacheDir: string, uri: string, header: string,
  uiLog: string, startMs: number, endExclusiveMs: number): number {
  const output = fs.openSync(uri, fs.OpenMode.WRITE_ONLY | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
  let collected = 0;
  try {
    const write = (value: string): void => {
      const bytes = new util.TextEncoder().encodeInto(value);
      if (fs.writeSync(output.fd, bytes.buffer) !== bytes.byteLength) { throw new Error('Incomplete diagnostic write'); }
    };
    write(LogRedactor.redact(header));
    const filtered = endExclusiveMs > startMs;
    const ring = filtered ? filterDiagnosticLines(uiLog, startMs, endExclusiveMs) : uiLog;
    if (!filtered || ring.length > 0) {
      write('\n===== current UI log ring =====\n' + LogRedactor.redact(ring) + '\n');
      if (filtered) { collected++; }
    }
    const logs: string[] = [];
    for (const role of ['app', 'vpn', 'quick', 'work']) {
      for (const suffix of ['.2', '.1', '']) { logs.push(`diagnostics/${role}.log${suffix}`); }
    }
    logs.push('diagnostics/memory-pressure.json');
    const runtime: string[] = ['core.log.3', 'core.log.2', 'core.log.1', 'core.log',
      'core_resources.jsonl.2', 'core_resources.jsonl.1', 'core_resources.jsonl', 'core_resources.json',
      'vpn_mem.json', 'vpn_status.json', 'vpn_heartbeat.txt', 'vpn_start_error.txt', 'vpn_launch_epoch.txt',
      'vpn_shortcut_outcome.txt'];
    for (let i = 0; i < logs.length + runtime.length; i++) {
      const isLog = i < logs.length;
      const name = isLog ? logs[i] : runtime[i - logs.length];
      const path = `${isLog ? filesDir : cacheDir}/${name}`;
      let section: string;
      try {
        const size = Number(fs.statSync(path).size);
        const limit = 2 * 1024 * 1024;
        const offset = Math.max(0, size - limit);
        let content = size > 0 ? fs.readTextSync(path, { offset: offset, length: Math.min(size, limit) }) : '';
        // Discard a cut first record, including any cut credential. Never export partial prefix.
        if (offset > 0) {
          const newline = content.indexOf('\n');
          content = newline >= 0 ? content.substring(newline + 1) : '[oversized single record omitted]';
        }
        if (filtered) {
          content = filterDiagnosticLines(content, startMs, endExclusiveMs);
          if (content.length === 0) { continue; }
        }
        section = `\n\n===== ${name} (${size} bytes${offset > 0 ? ', tail truncated' : ''}) =====\n`
          + LogRedactor.redact(content);
        collected++;
      } catch (e) {
        if (filtered) { continue; }
        section = `\n\n===== ${name}: unavailable =====\n${LogRedactor.redact(String(e))}`;
      }
      // Source errors are isolated; destination errors must fail the whole export.
      write(section);
    }
    write(`\n\nEND collectedSources=${collected}\n`);
  } finally { fs.closeSync(output); }
  return collected;
}

export class DiagnosticExportService {
  /** Returns -1 when the document picker was canceled. */
  static async save(context: Context, state: string, range: DiagnosticDateRange | null): Promise<number> {
    const dialog = new picker.DocumentViewPicker(context);
    const options = new picker.DocumentSaveOptions();
    options.newFileNames = ['TunboxSub-diagnostics-' + Date.now() + '.txt'];
    options.fileSuffixChoices = ['诊断日志|.txt'];
    const uris = await dialog.save(options);
    return uris.length > 0 ? await DiagnosticExportService.export(context, uris[0], state, range) : -1;
  }

  static async export(context: Context, uri: string, state: string,
    range: DiagnosticDateRange | null = null): Promise<number> {
    if (range !== null && !range.valid()) { throw new Error('Invalid diagnostic date range'); }
    PersistentLogStore.flush();
    const header = `TunboxSub diagnostics v1\nversion=${AppInfo.version()}\ncollectedAt=${new Date().toISOString()}\n`
      + `deviceType=${deviceInfo.deviceType}\nmodel=${deviceInfo.productModel}\nos=${deviceInfo.osFullName}\n`
      + `sdk=${deviceInfo.sdkApiVersion}\nstate=${state}\n`
      + 'Memory display: VPN process PSS+SwapPss in KiB, fresh within 15s. Core RSS and Go heap are separate metrics.\n'
      + 'Coverage: bounded app/VPN process logs, native core stdout/stderr, resource history and runtime markers.\n'
      + 'System-wide hilog and privileged crash dumps are not accessible to a normal application.\n'
      + 'Privacy: no configuration YAML, subscription database or preferences; URLs/credentials/IPs are redacted.\n'
      + 'Please review this report before sharing; arbitrary log content may still identify your network.\n'
      + (range === null ? '' : 'rangeStart=' + new Date(range.startMs).toISOString()
        + '\nrangeEndExclusive=' + new Date(range.endExclusiveMs).toISOString()
        + '\nRecords without a verifiable timestamp are omitted in date-range exports.\n');
    return await taskpool.execute(writeDiagnosticReport, context.filesDir, context.cacheDir, uri, header,
      AppLogger.dump().join('\n'), range?.startMs ?? 0, range?.endExclusiveMs ?? 0) as number;
  }
}

/** Bounds use the device's local calendar, including both selected dates. */
export class DiagnosticDateRange {
  startMs: number;
  endExclusiveMs: number;

  constructor(start: Date, end: Date) {
    this.startMs = new Date(start.getFullYear(), start.getMonth(), start.getDate()).getTime();
    this.endExclusiveMs = new Date(end.getFullYear(), end.getMonth(), end.getDate() + 1).getTime();
  }

  static around(timestamp: number, radiusMs: number): DiagnosticDateRange {
    const range = new DiagnosticDateRange(new Date(timestamp), new Date(timestamp));
    range.startMs = timestamp - radiusMs;
    range.endExclusiveMs = timestamp + radiusMs + 1;
    return range;
  }

  valid(): boolean {
    return Number.isFinite(this.startMs) && Number.isFinite(this.endExclusiveMs) && this.startMs < this.endExclusiveMs;
  }

  static dateLabel(date: Date): string {
    return date.getFullYear() + '-' + String(date.getMonth() + 1).padStart(2, '0')
      + '-' + String(date.getDate()).padStart(2, '0');
  }
}

/** Keep only complete records that carry a timestamp with a known time basis. */
export function filterDiagnosticLines(content: string, startMs: number, endExclusiveMs: number): string {
  const selected: string[] = [];
  for (const line of content.split('\n')) {
    const iso = /^(?:\s*time=")?(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\.(\d+))?(Z|[+-]\d{2}:\d{2})(?=["\s]|$)/.exec(line);
    let timestamp = NaN;
    if (iso !== null) {
      const milliseconds = (iso[2] || '').padEnd(3, '0').substring(0, 3);
      timestamp = Date.parse(iso[1] + '.' + milliseconds + iso[3]);
    } else if (line.trimStart().startsWith('{')) {
      const epoch = /"(?:sampledAt|ts)"\s*:\s*(\d{13})(?=\s*[,}])/.exec(line);
      if (epoch !== null) { timestamp = Number(epoch[1]); }
    }
    if (timestamp >= startMs && timestamp < endExclusiveMs) { selected.push(line); }
  }
  return selected.join('\n');
}

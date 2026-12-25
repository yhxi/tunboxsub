export class RouteLogRecord {
  id: number = 0;
  captureId: number = 0;
  profileId: string = '';
  receivedAt: number = 0;
  network: string = '';
  source: string = '';
  app: string = '';
  destination: string = '';
  rule: string = '';
  route: string = '';
  failed: boolean = false;
  interrupted: boolean = false;
}

/** HarmonyOS can report either the bundle process or a named subprocess. */
export function matchesRouteLogBundle(process: string, bundle: string): boolean {
  return bundle.length > 0 && (process === bundle || process.startsWith(bundle + ':'));
}

/** Mihomo emits one route decision per established flow and a different line for failed dials. */
export function parseRouteLog(text: string, receivedAt: number): RouteLogRecord | null {
  const prefix = /^\[(TCP|UDP)\] (.+)$/.exec(text.trim());
  if (prefix === null) { return null; }
  const body = prefix[2];
  const row = new RouteLogRecord();
  row.receivedAt = receivedAt;
  row.network = prefix[1];
  if (body.startsWith('dial ')) {
    const failure = /^dial (.+?)(?: \(match (.*?)\))? ((?:\S+?:\d+)(?:\([^)]*\))?) --> (\S+) error: /.exec(body);
    if (failure === null) { return null; }
    row.route = failure[1];
    row.rule = failure[2] ?? '';
    row.source = failure[3];
    row.destination = failure[4];
    row.failed = true;
  } else {
    const route = /^(.*?) --> (\S+)(?: match (.+?)| doesn't match any rule)? using (.+)$/.exec(body);
    if (route === null) { return null; }
    row.source = route[1];
    row.destination = route[2];
    row.rule = route[3] ?? '';
    row.route = route[4];
  }
  const detail = /^(.+:\d+)\(([^)]*)\)$/.exec(row.source);
  if (detail !== null) {
    row.source = detail[1];
    const process = detail[2].replace(/(?:^|,\s*)uid=\d+$/, '').trim();
    row.app = process;
  }
  return row;
}

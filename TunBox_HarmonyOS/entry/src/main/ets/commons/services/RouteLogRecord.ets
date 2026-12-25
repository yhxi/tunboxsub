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

export enum RouteLogAppMatch {
  NONE = 0,
  PACKAGE = 1,
  DOMAIN = 2
}

export class RouteLogAppHint {
  readonly bundle: string;
  readonly label: string;
  readonly aliases: string[];
  readonly domainSuffixes: string[];

  constructor(bundle: string, label: string, aliases: string[], domainSuffixes: string[]) {
    this.bundle = bundle;
    this.label = label;
    this.aliases = aliases;
    this.domainSuffixes = domainSuffixes;
  }
}

// Service-domain hints are only used when the log carries no app identity.
const ROUTE_LOG_APP_HINTS: RouteLogAppHint[] = [
  new RouteLogAppHint('com.sinovatech.unicom.ha', '中国联通', ['联通', '10010'], ['10010.com', 'chinaunicom.cn'])
];

export function routeLogHintForBundle(bundle: string): RouteLogAppHint | undefined {
  return ROUTE_LOG_APP_HINTS.find((hint: RouteLogAppHint): boolean => hint.bundle === bundle);
}

export function routeLogDomainHint(destination: string): RouteLogAppHint | undefined {
  const host = destination.toLowerCase().replace(/:\d+$/, '').replace(/\.$/, '');
  return ROUTE_LOG_APP_HINTS.find((hint: RouteLogAppHint): boolean => hint.domainSuffixes.some(
    (suffix: string): boolean => host === suffix || host.endsWith('.' + suffix)));
}

export function matchRouteLogApp(row: RouteLogRecord, bundle: string): RouteLogAppMatch {
  if (row.interrupted || bundle.length === 0) { return RouteLogAppMatch.NONE; }
  if (row.app.length > 0) {
    return matchesRouteLogBundle(row.app, bundle) ? RouteLogAppMatch.PACKAGE : RouteLogAppMatch.NONE;
  }
  return routeLogDomainHint(row.destination)?.bundle === bundle ? RouteLogAppMatch.DOMAIN : RouteLogAppMatch.NONE;
}

export function routeLogSearchMatches(row: RouteLogRecord, key: string,
  targetBundle: string, targetLabel: string): boolean {
  if (row.destination.toLowerCase().includes(key) || row.app.toLowerCase().includes(key)) { return true; }
  const hint = row.app.length > 0
    ? ROUTE_LOG_APP_HINTS.find((item: RouteLogAppHint): boolean => matchesRouteLogBundle(row.app, item.bundle))
    : routeLogDomainHint(row.destination);
  return (hint !== undefined && (hint.bundle.includes(key) || hint.label.toLowerCase().includes(key)
    || hint.aliases.some((alias: string): boolean => alias.toLowerCase().includes(key))))
    || (targetLabel.toLowerCase().includes(key) && matchRouteLogApp(row, targetBundle) !== RouteLogAppMatch.NONE);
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

import { ClashApiService } from './ClashApiService';
import { ConnState, ConnectionOrchestrator } from './ConnectionOrchestrator';
import { ConnEvent, ConnEventKind, ConnectionEvents } from './ConnectionEvents';
import { CoreLogLine, CoreLogStream } from './CoreLogStream';
import { RouteLogRecord, parseRouteLog } from './RouteLogRecord';
import { SettingsService } from './SettingsService';

const MAX_ROWS = 3000;
const MINUTE_MS = 60000;
const CAPTURE_MINUTES = 10;
const HANDSHAKE_TIMEOUT_MS = 8000;
const STABLE_STREAM_MS = 15000;
const MAX_RETRY_MS = 30000;

/** Capture state belongs to its consumer. Pages can detach while recording continues. */
export class RouteLogCapture {
  private static readonly shared: RouteLogCapture = new RouteLogCapture();

  static instance(): RouteLogCapture { return RouteLogCapture.shared; }

  private readonly stream: CoreLogStream = new CoreLogStream((line: CoreLogLine): void => this.append(line));
  private rows: RouteLogRecord[] = [];
  private listeners: (() => void)[] = [];
  private context: Context | null = null;
  private api: ClashApiService | null = null;
  private requested: boolean = false;
  private opening: boolean = false;
  private waitingForTunnel: boolean = false;
  private recheckAfterOpen: boolean = false;
  private generation: number = 0;
  private eventToken: number = -1;
  private globalTimer: number = -1;
  private globalBusy: boolean = false;
  private retryTimer: number = -1;
  private handshakeTimer: number = -1;
  private retryCount: number = 0;
  private openedAt: number = 0;
  private openedDuringCapture: boolean = false;
  private startWindowOnOpen: boolean = false;
  private failure: string = '';
  private rowId: number = 0;
  private captureId: number = 0;
  private capturingProfileId: string = '';
  private dropped: number = 0;
  private droppedThisCapture: number = 0;
  private deadline: number = 0;
  private durationSeconds: number = CAPTURE_MINUTES * 60;
  private expiryTimer: number = -1;
  private expired: boolean = false;
  private gapOpen: boolean = false;

  private readonly countdownKey: string;

  constructor(countdownKey: string = 'route_log_minutes') {
    this.countdownKey = countdownKey;
    this.stream.addListener((): void => this.onStreamPhase());
  }

  enabled(): boolean { return this.requested; }
  currentCaptureId(): number { return this.captureId; }
  timedOut(): boolean { return this.expired; }
  captureDurationSeconds(): number { return this.durationSeconds; }
  hasOpenedStream(): boolean { return this.openedDuringCapture; }
  remainingSeconds(): number {
    return this.requested ? Math.max(0, Math.ceil((this.deadline - Date.now()) / 1000)) : 0;
  }

  private updateCountdown(): void {
    if (!this.requested) { return; }
    const remaining = this.deadline - Date.now();
    if (remaining <= 0) {
      this.expired = true;
      this.stop();
      return;
    }
    const minutes = Math.ceil(remaining / MINUTE_MS);
    if (this.countdownKey.length > 0) { AppStorage.setOrCreate(this.countdownKey, minutes); }
    this.expiryTimer = setTimeout((): void => {
      this.expiryTimer = -1;
      this.updateCountdown();
    }, remaining - (minutes - 1) * MINUTE_MS);
  }

  private expireIfDue(): boolean {
    if (!this.requested || Date.now() < this.deadline) { return false; }
    this.expired = true;
    this.stop();
    return true;
  }
  omittedCount(allCaptures: boolean = true): number {
    return allCaptures ? this.dropped : this.droppedThisCapture;
  }
  hasRows(): boolean { return this.rows.length > 0; }
  hasCurrentRows(): boolean { return this.rows[this.rows.length - 1]?.captureId === this.captureId; }
  failureReason(): string { return this.failure; }
  snapshot(allCaptures: boolean = true): RouteLogRecord[] {
    const selected = allCaptures ? this.rows.slice()
      : this.rows.filter(row => row.captureId === this.captureId);
    return selected.reverse();
  }

  phase(): string {
    if (!this.requested) { return 'idle'; }
    if (this.opening) { return 'connecting'; }
    if (this.waitingForTunnel) { return this.openedDuringCapture ? 'paused' : 'waiting'; }
    if (this.retryTimer >= 0) { return 'retrying'; }
    return this.stream.phase();
  }

  start(context: Context, seconds: number = CAPTURE_MINUTES * 60, startWindowOnOpen: boolean = false): void {
    if (this.requested) { return; }
    this.context = context;
    this.captureId++;
    this.capturingProfileId = '';
    this.droppedThisCapture = 0;
    this.requested = true;
    this.expired = false;
    this.gapOpen = false;
    this.startWindowOnOpen = startWindowOnOpen;
    this.openedDuringCapture = false;
    this.durationSeconds = Number.isFinite(seconds) ? Math.min(CAPTURE_MINUTES * 60, Math.max(1, Math.floor(seconds)))
      : CAPTURE_MINUTES * 60;
    this.deadline = Date.now() + this.durationSeconds * 1000;
    this.updateCountdown();
    this.retryCount = 0;
    this.eventToken = ConnectionEvents.subscribe((event: ConnEvent): void => {
      const connected = event.kind === ConnEventKind.STATE && event.state === ConnState.CONNECTED;
      if (event.kind === ConnEventKind.EXIT || connected) {
        // The committed session can arrive while open() is still reading the previous snapshot.
        if (this.opening) { this.recheckAfterOpen = true; }
        else if (connected || this.waitingForTunnel) { this.refresh(); }
        return;
      }
      if (event.kind === ConnEventKind.TRAFFIC && this.waitingForTunnel) { this.refresh(); }
      if (event.kind === ConnEventKind.STATE) {
        this.markInterrupted();
        this.closeStream();
        this.retryCount = 0;
        this.waitingForTunnel = true;
        this.emit();
      }
    });
    this.refresh();
  }

  stop(): void {
    this.requested = false;
    if (this.expiryTimer >= 0) { clearTimeout(this.expiryTimer); this.expiryTimer = -1; }
    if (this.countdownKey.length > 0) { AppStorage.setOrCreate(this.countdownKey, 0); }
    this.context = null;
    this.waitingForTunnel = false;
    if (this.eventToken >= 0) {
      ConnectionEvents.unsubscribe(this.eventToken);
      this.eventToken = -1;
    }
    this.closeStream();
    this.failure = '';
    this.emit();
  }

  clear(): void {
    this.rows = [];
    this.dropped = 0;
    this.droppedThisCapture = 0;
    this.emit();
  }

  discardCurrent(): void {
    if (this.requested) { this.stop(); }
    this.rows = this.rows.filter((row: RouteLogRecord): boolean => row.captureId !== this.captureId);
    this.droppedThisCapture = 0;
    this.emit();
  }

  addListener(listener: () => void): void {
    if (!this.listeners.includes(listener)) { this.listeners.push(listener); }
  }

  removeListener(listener: () => void): void {
    this.listeners = this.listeners.filter((current: () => void): boolean => current !== listener);
  }

  refresh(): void {
    if (this.expireIfDue()) { return; }
    const context = this.context;
    const phase = this.stream.phase();
    if (!this.requested || context === null || this.opening || phase === 'open' || phase === 'connecting') { return; }
    this.clearRetry();
    this.opening = true;
    this.waitingForTunnel = false;
    const generation = ++this.generation;
    this.emit();
    this.open(context, generation).catch((): void => {
      if (this.generation === generation) {
        this.retryAfterFailure(this.api === null ? 'controller' : 'handshake');
      }
    }).finally((): void => {
      if (this.generation === generation) {
        this.opening = false;
        const recheck = this.recheckAfterOpen && this.waitingForTunnel;
        this.recheckAfterOpen = false;
        if (recheck) { this.refresh(); }
        else { this.emit(); }
      }
    });
  }

  private async open(context: Context, generation: number): Promise<void> {
    await SettingsService.init(context);
    const orchestrator = ConnectionOrchestrator.instance();
    orchestrator.init(context);
    const snapshot = await SettingsService.loadSnapshot();
    if (generation !== this.generation) { return; }
    if (!snapshot.desiredConnected || snapshot.phase !== 'connected') {
      this.waitingForTunnel = true;
      return;
    }
    const api = await orchestrator.activeTunnelLatencyApi(snapshot);
    if (generation !== this.generation || this.expireIfDue()) { return; }
    if (api === null) { this.retryAfterFailure('controller'); return; }
    this.api = api;
    this.capturingProfileId = orchestrator.getCurrentConnectionTarget()?.profileId || orchestrator.appliedProfile();
    this.handshakeTimer = setTimeout((): void => {
      if (generation === this.generation) { this.retryAfterFailure('handshake'); }
    }, HANDSHAKE_TIMEOUT_MS);
    this.stream.connect(api.currentPort(), api.currentSecret(), 'info');
  }

  private onStreamPhase(): void {
    const phase = this.stream.phase();
    if (phase === 'open') {
      if (!this.requested || this.expireIfDue()) { return; }
      this.clearHandshakeTimeout();
      this.openedAt = Date.now();
      if (this.startWindowOnOpen && !this.openedDuringCapture) {
        if (this.expiryTimer >= 0) { clearTimeout(this.expiryTimer); this.expiryTimer = -1; }
        this.deadline = this.openedAt + this.durationSeconds * 1000;
        this.updateCountdown();
      }
      this.openedDuringCapture = true;
      this.gapOpen = false;
      this.failure = '';
    } else if (phase === 'closed' && this.requested) {
      const connected = this.openedAt > 0;
      if (connected && Date.now() - this.openedAt >= STABLE_STREAM_MS) { this.retryCount = 0; }
      this.retryAfterFailure(connected ? 'interrupted' : 'handshake');
      return;
    }
    this.emit();
  }

  private retryAfterFailure(reason: string): void {
    if (this.expireIfDue()) { return; }
    this.markInterrupted();
    this.closeStream();
    if (!this.requested || this.waitingForTunnel) { return; }
    this.failure = reason;
    const delay = Math.min(MAX_RETRY_MS, 1000 * Math.pow(2, this.retryCount));
    this.retryCount = Math.min(this.retryCount + 1, 5);
    const generation = this.generation;
    this.retryTimer = setTimeout((): void => {
      if (generation !== this.generation) { return; }
      this.retryTimer = -1;
      this.refresh();
    }, delay);
    this.emit();
  }

  private clearHandshakeTimeout(): void {
    if (this.handshakeTimer >= 0) { clearTimeout(this.handshakeTimer); this.handshakeTimer = -1; }
  }

  private clearRetry(): void {
    if (this.retryTimer >= 0) { clearTimeout(this.retryTimer); this.retryTimer = -1; }
  }

  private closeStream(): void {
    ++this.generation;
    this.opening = false;
    this.recheckAfterOpen = false;
    this.openedAt = 0;
    this.api = null;
    this.clearRetry();
    this.clearHandshakeTimeout();
    if (this.globalTimer >= 0) { clearTimeout(this.globalTimer); this.globalTimer = -1; }
    this.globalBusy = false;
    this.stream.close();
  }

  private append(line: CoreLogLine): void {
    if (!this.requested || this.expireIfDue() || this.stream.phase() !== 'open' || line.text.length > 4096) { return; }
    const row = parseRouteLog(line.text, line.receivedAt);
    if (row === null) { return; }
    this.addRow(row);
    this.emit();
    if (!row.failed && row.route === 'GLOBAL') { this.scheduleGlobalLookup(); }
  }

  private markInterrupted(): void {
    if (!this.requested || !this.openedDuringCapture || this.gapOpen) { return; }
    this.gapOpen = true;
    const gap = new RouteLogRecord();
    gap.receivedAt = Date.now();
    gap.interrupted = true;
    this.addRow(gap);
  }

  private addRow(row: RouteLogRecord): void {
    row.id = ++this.rowId;
    row.captureId = this.captureId;
    row.profileId = this.capturingProfileId;
    this.rows.push(row);
    if (this.rows.length > MAX_ROWS) {
      const removed = this.rows.shift();
      this.dropped++;
      if (removed?.captureId === this.captureId) { this.droppedThisCapture++; }
    }
  }

  private scheduleGlobalLookup(): void {
    if (this.globalTimer >= 0 || this.globalBusy) { return; }
    this.globalTimer = setTimeout((): void => {
      this.globalTimer = -1;
      this.resolveGlobalRoutes();
    }, 350);
  }

  private async resolveGlobalRoutes(): Promise<void> {
    const api = this.api;
    if (api === null || !this.requested) { return; }
    const generation = this.generation;
    const startedAt = Date.now();
    this.globalBusy = true;
    try {
      const entries = await api.listConnections();
      if (entries === null || generation !== this.generation) { return; }
      const recent = this.rows.filter((row: RouteLogRecord): boolean =>
        !row.failed && row.route === 'GLOBAL' && Math.abs(startedAt - row.receivedAt) <= 4000);
      let changed = false;
      for (const entry of entries) {
        if (entry.chains.length === 0 || entry.source.length === 0 || entry.host.length === 0) { continue; }
        const host = entry.host.includes(':') ? '[' + entry.host + ']' : entry.host;
        const destination = `${host}:${entry.port}`;
        const row = recent.find((item: RouteLogRecord): boolean => item.source === entry.source
          && item.destination === destination && item.network.toLowerCase() === entry.network
          && Math.abs(item.receivedAt - entry.startMs) <= 4000);
        if (row !== undefined) {
          row.route = `GLOBAL[${entry.chains[0]}]`;
          changed = true;
        }
      }
      if (changed) { this.emit(); }
    } finally {
      if (generation === this.generation) {
        this.globalBusy = false;
        if (this.rows.some((row: RouteLogRecord): boolean => row.route === 'GLOBAL' && row.receivedAt > startedAt)) {
          this.scheduleGlobalLookup();
        }
      }
    }
  }

  private emit(): void {
    for (const listener of this.listeners) { listener(); }
  }
}

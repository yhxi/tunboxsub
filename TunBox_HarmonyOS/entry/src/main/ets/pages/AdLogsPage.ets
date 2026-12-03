import { promptAction } from '@kit.ArkUI';
import { util } from '@kit.ArkTS';
import { TopNavBar } from '../components/TopNavBar';
import { RouteLogRows } from '../components/RouteLogRows';
import { AppSettings, FeatureModulePresetRule, FeatureModuleSetting } from '../commons/models/AppSettings';
import { AdStartupReview } from '../commons/services/AdStartupReview';
import { CaptureAdCatalog } from '../commons/services/CaptureAdCatalog';
import { FeatureModule, FeatureModules } from '../commons/services/FeatureModules';
import { FeatureRuleApply } from '../commons/services/FeatureRuleApply';
import { FeatureModuleWorkspace, ModuleImportParams } from '../commons/services/FeatureModuleWorkspace';
import { LogAdCollectionEntry, LogAdRuleChange, RouteLogAdRules } from '../commons/services/RouteLogAdRules';
import { RouteLogCapture } from '../commons/services/RouteLogCapture';
import { RouteLogRecord } from '../commons/services/RouteLogRecord';
import { SettingsService } from '../commons/services/SettingsService';
import { TunBoxColors, TunBoxGeometry } from '../theme/TunBoxTokens';
import { TunBoxTextColors } from '../theme/TextColors';

class LogAdModuleOption {
  id: string = '';
  title: string = '';
  active: boolean = false;
}

class AdLogMark {
  id: number = 0;
  captureId: number = 0;
  time: number = 0;
  label: string = '';
}

class AdRetestHit {
  readonly domain: string;
  readonly row: RouteLogRecord;
  private readonly records: RouteLogRecord[] = [];
  count: number = 1;
  first: number;
  last: number;

  constructor(domain: string, row: RouteLogRecord) {
    this.domain = domain;
    this.row = row;
    this.first = row.receivedAt;
    this.last = row.receivedAt;
    this.records.push(row);
  }

  add(row: RouteLogRecord): void {
    this.count++;
    this.first = Math.min(this.first, row.receivedAt);
    this.last = Math.max(this.last, row.receivedAt);
    this.records.push(row);
  }

  timing(): string {
    const sorted = this.records.slice().sort((a: RouteLogRecord, b: RouteLogRecord): number =>
      a.receivedAt - b.receivedAt);
    const labels = sorted.slice(0, 5).map((entry: RouteLogRecord): string =>
      (entry.network ? entry.network + ' ' : '') + '+' + ((entry.receivedAt - this.first) / 1000).toFixed(1) + '秒');
    if (sorted.length > 5) { labels.push('另有 ' + (sorted.length - 5) + ' 次'); }
    return labels.join(' · ');
  }
}

class AdLogGroup {
  readonly domain: string;
  readonly latest: RouteLogRecord;
  direct: number = 0;
  blocked: number = 0;
  failed: number = 0;
  proxy: number = 0;

  constructor(domain: string, latest: RouteLogRecord) {
    this.domain = domain;
    this.latest = latest;
  }

  count(): number { return this.direct + this.blocked + this.failed + this.proxy; }

  add(route: string): void {
    switch (route) {
      case 'direct': this.direct++; break;
      case 'blocked': this.blocked++; break;
      case 'failed': this.failed++; break;
      default: this.proxy++;
    }
  }

  summary(): string {
    const labels: string[] = [];
    if (this.direct > 0) { labels.push('直连 ' + this.direct); }
    if (this.blocked > 0) { labels.push('拦截 ' + this.blocked); }
    if (this.failed > 0) { labels.push('失败 ' + this.failed); }
    if (this.proxy > 0) { labels.push('代理 ' + this.proxy); }
    return labels.join(' · ');
  }
}

const adCapture = new RouteLogCapture('ad_log_minutes');
const MARK_BEFORE_MS = 20000;
const MARK_AFTER_MS = 10000;
const QUICK_CAPTURE_SECONDS = 30;
let adMarks: AdLogMark[] = [];
let lastAdMarkId = 0;
let analyzedQuickCapture = 0;
let lastRetestCaptureId = 0;

@Entry
@Component
struct AdLogsPage {
  @StorageLink('theme_revision') themeRevision: number = 0;
  @StorageLink('ad_log_minutes') private remainingMinutes: number = 0;
  @StorageLink('feature_rule_apply_status') private applyStatus: string = '';
  @StorageLink('feature_module_created') @Watch('onModuleCreated') private moduleCreated: number = 0;
  @State private phase: string = 'idle';
  @State private logFailure: string = '';
  @State private recording: boolean = false;
  @State private keyword: string = '';
  @State private selectedApp: string = '';
  @State private apps: string[] = [];
  @State private count: number = 0;
  @State private domainCount: number = 0;
  @State private hasRecords: boolean = false;
  @State private canMark: boolean = false;
  @State private allCaptures: boolean = false;
  @State private routeFilter: string = '';
  @State private adDomain: string = '';
  @State private adModules: LogAdModuleOption[] = [];
  @State private adModuleIndex: number = 0;
  @State private adBusy: boolean = false;
  @State private adNotice: string = '';
  @State private adUndo: LogAdRuleChange | null = null;
  @State private suspectedOnly: boolean = true;
  @State private addedView: boolean = false;
  @State private collectionLoading: boolean = false;
  @State private collectionCount: number = 0;
  @State private collectionQuery: string = '';
  @State private selectingModule: boolean = false;
  @State private moduleDomains: string[] = [];
  @State private moduleTitle: string = '';
  @State private includeSubdomains: boolean = false;
  @State private quickCapture: boolean = false;
  @State private manualQuick: boolean = false;
  @State private manualCandidatesOnly: boolean = false;
  @State private awaitingHomeSample: boolean = false;
  @State private recordingHomeSample: boolean = false;
  @State private showLogDetails: boolean = false;
  @State private compactDetails: boolean = false;
  @State private captureSelection: string[] = [];
  @State private catalogMatches: string[] = [];
  @State private autoSelecting: boolean = false;
  @State private automaticModuleId: string = '';
  @State private automaticModuleSaved: boolean = false;
  @State private automaticModuleEnabled: boolean = false;
  @State private automaticReadyRules: number = 0;
  @State private visibleAdCandidates: number = 0;
  @State private showTargetName: boolean = false;
  @State private targetName: string = '';
  @State private automaticModuleDomains: string[] = [];
  @State private retestId: string = '';
  @State private observedAd: number = 0;
  @State private observedStartup: number = 0;
  @State private retestResult: string = '';
  @State private retestHits: AdRetestHit[] = [];
  @State private retestChecking: boolean = false;
  @State private retestRules: string = '';
  @State private retestDomainCount: number = 0;
  @State private secondsLeft: number = 0;
  @State private marks: AdLogMark[] = [];
  @State private selectedMarkId: number = 0;
  @State private detailDomain: string = '';
  @State private pendingApplyDestination: string = '';
  private collection: LogAdCollectionEntry[] = [];
  private readonly capture: RouteLogCapture = adCapture;
  private readonly results: RouteLogRows<AdLogGroup> = new RouteLogRows<AdLogGroup>();
  private readonly retestRows: RouteLogRows<AdLogGroup> = new RouteLogRows<AdLogGroup>();
  private retestCaptureId: number = 0;
  @State private completedRetestId: number = 0;
  private readonly addedRows: RouteLogRows<LogAdCollectionEntry> = new RouteLogRows<LogAdCollectionEntry>();
  private flushTimer: number = -1;
  private countdownTimer: number = -1;
  private previewOpened: boolean = false;
  private automaticModuleTitle: string = '';
  private manualCandidates: string[] = [];
  private openingSample: RouteLogRecord[] = [];
  private openingApp: string = '';
  private autoSelectionEpoch: number = 0;
  private startedFromEntry: boolean = false;
  private detectedApp: string = '';
  private appNameHint: string = '';
  private readonly listener: () => void = (): void => this.scheduleRefresh();

  aboutToAppear(): void {
    const params = this.getUIContext().getRouter().getParams() as Record<string, string> | undefined;
    if (params?.['verifyModuleId']) { this.retestId = params['verifyModuleId']; }
  }

  onPageShow(): void {
    const params = this.getUIContext().getRouter().getParams() as Record<string, string> | undefined;
    this.marks = adMarks.slice();
    this.capture.addListener(this.listener);
    this.capture.refresh();
    this.refresh();
    if (params?.['startAutoCapture'] === 'yes' && !this.startedFromEntry) {
      this.startedFromEntry = true;
      if (!this.capture.enabled() && !this.adBusy && !this.automaticModuleSaved) { this.toggle(true); }
    }
    if (this.countdownTimer < 0) {
      this.countdownTimer = setInterval((): void => {
        if (this.quickCapture && this.recording) { this.secondsLeft = this.capture.remainingSeconds(); }
      }, 250);
    }
    if (this.addedView) { this.loadAdCollection(); }
  }

  onPageHide(): void { this.detach(); }
  aboutToDisappear(): void {
    this.detach();
    this.discardOwnedRetest();
  }

  private detach(): void {
    this.capture.removeListener(this.listener);
    if (this.flushTimer >= 0) { clearTimeout(this.flushTimer); this.flushTimer = -1; }
    if (this.countdownTimer >= 0) { clearInterval(this.countdownTimer); this.countdownTimer = -1; }
  }

  private scheduleRefresh(): void {
    if (this.flushTimer >= 0) { return; }
    this.flushTimer = setTimeout((): void => {
      this.flushTimer = -1;
      this.refresh();
    }, 180);
  }

  private refresh(): void {
    const captureId = this.capture.currentCaptureId();
    const foreignCapture = (this.retestId.length > 0 || captureId === lastRetestCaptureId) &&
      captureId !== this.retestCaptureId;
    this.recording = !foreignCapture && this.capture.enabled();
    this.quickCapture = this.capture.captureDurationSeconds() === QUICK_CAPTURE_SECONDS;
    this.secondsLeft = this.capture.remainingSeconds();
    if (!foreignCapture && !this.recording && this.quickCapture && captureId > analyzedQuickCapture) {
      this.finishQuickCapture();
    }
    const mark = this.selectedMark();
    const snapshot = this.allCaptures || mark !== undefined ? this.capture.snapshot(true) : this.latestReviewRows();
    const rows = mark === undefined ? snapshot : snapshot.filter((row: RouteLogRecord): boolean =>
      row.captureId === mark.captureId && row.receivedAt >= mark.time - MARK_BEFORE_MS
        && row.receivedAt <= mark.time + MARK_AFTER_MS);
    const apps = Array.from(new Set(rows.map((row: RouteLogRecord): string => row.app)
      .filter((app: string): boolean => app.length > 0))).sort();
    if (this.apps.join('\n') !== apps.join('\n')) { this.apps = apps; }
    if (this.selectedApp.length > 0 && !apps.includes(this.selectedApp)) { this.selectedApp = ''; }
    const filtered = this.filteredRows(rows);
    if (this.quickCapture && !this.manualQuick && !this.showLogDetails && this.retestId.length === 0) {
      filtered.sort((a: AdLogGroup, b: AdLogGroup): number => this.captureDomainRank(b.domain) - this.captureDomainRank(a.domain));
    }
    this.results.replace(filtered);
    this.count = filtered.length;
    this.domainCount = filtered.filter((group: AdLogGroup): boolean => !group.latest.interrupted).length;
    this.visibleAdCandidates = filtered.filter((group: AdLogGroup): boolean => this.captureDomainRank(group.domain) > 0).length;
    this.hasRecords = this.capture.hasRows();
    this.canMark = this.recording || this.capture.hasCurrentRows();
    this.phase = this.capture.phase();
    this.logFailure = this.capture.failureReason();
  }

  private captureDomainRank(domain: string): number {
    if (domain.length === 0 || FeatureModules.protectsRule(domain, false)) { return 0; }
    if (this.catalogMatches.includes(domain) || FeatureModules.knownAdSignal(domain).length > 0) { return 2; }
    return this.captureDomainHasAdText(domain) || this.automaticModuleDomains.includes(domain)
      || FeatureModules.adSignal(domain).length > 0 ? 1 : 0;
  }

  private captureEvidence(domain: string): string {
    if (this.catalogMatches.includes(domain)) { return '在线规则库命中'; }
    const known = FeatureModules.knownAdSignal(domain);
    if (known.length > 0) { return known; }
    if (this.automaticModuleDomains.includes(domain)) { return '采集候选'; }
    if (this.captureDomainHasAdText(domain)) { return '域名含 ad'; }
    return '';
  }

  private captureDomainHasAdText(domain: string): boolean {
    return domain.toLowerCase().includes('ad');
  }

  private latestReviewRows(): RouteLogRecord[] {
    return !this.recordingHomeSample && this.openingSample.length > 0
      ? this.openingSample : this.capture.snapshot(false);
  }

  private filteredRows(rows: RouteLogRecord[], allDomains: boolean = false): AdLogGroup[] {
    const key = allDomains ? '' : this.keyword.trim().toLowerCase();
    const details = !allDomains && this.detailDomain.length > 0;
    const byDomain: Map<string, AdLogGroup> = new Map();
    const groups: AdLogGroup[] = [];
    for (const row of rows) {
      if (row.interrupted) {
        if (!allDomains && !details) { groups.push(new AdLogGroup('', row)); }
        continue;
      }
      const domain = FeatureModules.destinationDomain(row.destination);
      const route = this.routeKind(row);
      if (domain.length === 0 || (!allDomains && (!domain.includes(key)
        || (this.manualCandidatesOnly && !this.manualCandidates.includes(domain))
        || (this.detailDomain.length > 0 && this.detailDomain !== domain)
        || (this.selectedApp.length > 0 && this.selectedApp !== row.app)
        || (this.routeFilter.length > 0 && this.routeFilter !== route)
        || (this.suspectedOnly && this.routeFilter !== 'blocked' && FeatureModules.adSignal(domain).length === 0)))) {
        continue;
      }
      let group = details ? undefined : byDomain.get(domain);
      if (group === undefined) {
        group = new AdLogGroup(domain, row);
        groups.push(group);
        if (!details) { byDomain.set(domain, group); }
      }
      group.add(route);
    }
    return groups;
  }

  private selectedMark(): AdLogMark | undefined {
    return this.marks.find((mark: AdLogMark): boolean => mark.id === this.selectedMarkId);
  }

  private selectMark(id: number): void {
    this.detailDomain = '';
    this.selectedMarkId = id;
    this.suspectedOnly = id === 0;
    this.keyword = '';
    this.routeFilter = '';
    this.refresh();
  }

  private markIncident(label: string): void {
    if (!this.capture.enabled() && !this.capture.hasCurrentRows()) { return; }
    const mark = new AdLogMark();
    mark.id = ++lastAdMarkId;
    mark.captureId = this.capture.currentCaptureId();
    mark.time = Date.now();
    mark.label = label;
    adMarks = [mark].concat(adMarks).slice(0, 8);
    this.marks = adMarks.slice();
    this.selectMark(mark.id);
  }

  private clearAdLogs(): void {
    if (this.retestChecking || (this.capture.enabled() &&
      (this.retestId.length > 0 || this.capture.currentCaptureId() === lastRetestCaptureId))) { return; }
    adMarks = [];
    this.marks = [];
    this.selectedMarkId = 0;
    this.detailDomain = '';
    this.resetCapturedSelection();
    this.automaticModuleDomains = [];
    this.awaitingHomeSample = false;
    this.openingSample = [];
    this.retestCaptureId = 0;
    this.resetRetestResult();
    this.capture.clear();
    this.refresh();
  }

  private markOptions(): SelectOption[] {
    const options: SelectOption[] = [{ value: '所有时段' }];
    return options.concat(this.marks.map((mark: AdLogMark): SelectOption => ({ value: this.markLabel(mark) })));
  }

  private markLabel(mark: AdLogMark | undefined): string {
    return mark === undefined ? '所有时段' : mark.label + ' · ' + this.timeLabel(mark.time);
  }

  private markIndex(): number {
    return this.marks.findIndex((mark: AdLogMark): boolean => mark.id === this.selectedMarkId) + 1;
  }

  private toggle(quick: boolean = false, manual: boolean = false, home: boolean = false): void {
    if (this.adBusy || this.retestChecking) { return; }
    if (this.capture.enabled()) {
      const ownerId = this.capture.currentCaptureId();
      if (ownerId !== this.retestCaptureId && (this.retestId.length > 0 || ownerId === lastRetestCaptureId)) {
        this.adNotice = '另一轮采集仍在进行，请返回该页或等待结束。';
        return;
      }
      this.capture.stop();
    } else {
      this.resetModuleSelection();
      this.resetCapturedSelection();
      this.compactDetails = false;
      this.recordingHomeSample = quick && home && this.awaitingHomeSample;
      if (!this.recordingHomeSample) {
        this.openingSample = [];
        this.openingApp = '';
        this.awaitingHomeSample = false;
      }
      this.manualQuick = quick && manual;
      this.manualCandidatesOnly = false;
      this.manualCandidates = [];
      this.automaticModuleId = '';
      this.automaticModuleSaved = false;
      this.automaticModuleEnabled = false;
      this.automaticReadyRules = 0;
      this.automaticModuleDomains = [];
      this.resetRetestResult();
      this.showLogDetails = !quick;
      this.adNotice = '';
      this.addedView = false;
      this.allCaptures = false;
      this.selectedMarkId = 0;
      this.selectedApp = '';
      this.keyword = '';
      this.suspectedOnly = !quick;
      this.routeFilter = '';
      const retest = this.retestId.length > 0 && quick;
      this.capture.start(getContext(this) as Context, quick ? QUICK_CAPTURE_SECONDS : 600, retest);
      if (retest) {
        this.retestCaptureId = this.capture.currentCaptureId();
        lastRetestCaptureId = this.retestCaptureId;
      }
    }
    this.refresh();
  }

  private finishQuickCapture(): void {
    const captureId = this.capture.currentCaptureId();
    if ((this.retestId.length > 0 || captureId === lastRetestCaptureId) && captureId !== this.retestCaptureId) { return; }
    analyzedQuickCapture = captureId;
    const rows = this.capture.snapshot(false);
    if (this.retestId.length > 0) {
      this.finishRetest(rows);
      return;
    }
    if (this.recordingHomeSample) {
      this.finishHomeSample(rows);
      return;
    }
    const all = new Set<string>();
    const candidateApps = new Set<string>();
    const candidates: string[] = [];
    for (const entry of rows) {
      if (entry.interrupted || (this.selectedApp.length > 0 && entry.app !== this.selectedApp)) { continue; }
      const host = FeatureModules.destinationDomain(entry.destination);
      if (!host) { continue; }
      const ad = !FeatureModules.protectsRule(host, false) && FeatureModules.adSignal(host).length > 0;
      if (ad) { candidateApps.add(entry.app); }
      if (all.has(host)) { continue; }
      all.add(host);
      if (ad && candidates.length < FeatureModuleSetting.MAX_DOMAINS) {
        candidates.push(host);
      }
    }
    this.addedView = false;
    this.allCaptures = false;
    this.selectedMarkId = 0;
    this.routeFilter = '';
    this.detailDomain = '';
    this.suspectedOnly = false;
    this.selectingModule = false;
    this.moduleDomains = [];
    this.includeSubdomains = false;
    if (candidates.length === 0 && this.capture.omittedCount(false) === 0) {
      const scope = AdStartupReview.appScope(rows, this.selectedApp);
      const startup = AdStartupReview.shortlist(rows, scope);
      for (const item of startup) { candidates.push(item.domain); }
      if (startup.length > 0) {
        if (scope.length > 0) { candidateApps.add(scope); }
      }
    }
    if (this.manualQuick) {
      this.showLogDetails = true;
      this.suspectedOnly = false;
      this.manualCandidates = candidates;
      this.manualCandidatesOnly = candidates.length > 0;
      this.selectingModule = all.size > 0;
      this.moduleTitle = '手动采集 ' + this.timeLabel(Date.now()).slice(0, 5);
      this.adNotice = candidates.length > 0 ? `优先显示 ${candidates.length} 个候选。可切换全部域名。`
        : '没有筛出候选，可在本次记录中手动选择。';
      return;
    }
    if (candidates.length === 0) {
      const scope = AdStartupReview.appScope(rows, this.selectedApp);
      if (this.capture.omittedCount(false) === 0 && AdStartupReview.usableSample(rows, scope)) {
        this.openingSample = rows;
        this.openingApp = scope;
        this.awaitingHomeSample = true;
        this.adNotice = '本次未筛出合适域名。可直接补采首页对照。';
      } else {
        this.adNotice = all.size > 0 ? '开屏记录不完整，请重试。'
          : '未记录到带域名的连接。素材可能已缓存，也可能未经过 VPN。';
      }
      return;
    }
    const app = candidateApps.size === 1 ? Array.from(candidateApps)[0].trim() : '';
    this.createAutomaticDraft(candidates, app, rows);
  }

  private finishHomeSample(rows: RouteLogRecord[]): void {
    this.recordingHomeSample = false;
    const openingProfile = this.openingSample[0]?.profileId ?? '';
    const homeProfile = rows[0]?.profileId ?? '';
    if (this.capture.omittedCount(false) > 0 || !AdStartupReview.usableSample(rows, this.openingApp) ||
      (openingProfile.length > 0 && homeProfile.length > 0 && openingProfile !== homeProfile)) {
      this.adNotice = '首页记录不足或订阅已切换。请使用同一连接补采一次首页。';
      return;
    }
    const candidates = AdStartupReview.compare(this.openingSample, rows, this.openingApp);
    this.awaitingHomeSample = false;
    if (candidates.length === 0) {
      this.adNotice = '两轮记录没有筛出可单独拦截的域名。可以重采开屏，或改用手动采集。';
      return;
    }
    this.createAutomaticDraft(candidates, this.openingApp, this.openingSample);
  }

  private createAutomaticDraft(candidates: string[], app: string, rows: RouteLogRecord[]): void {
    const time = this.timeLabel(Date.now()).slice(0, 5);
    this.detectedApp = app;
    this.appNameHint = AdStartupReview.appNameHint(rows);
    this.automaticModuleTitle = '开屏去广告 ' + time;
    this.automaticModuleId = FeatureModules.GENERATED_PREFIX + util.generateRandomUUID();
    this.automaticModuleDomains = candidates;
  }

  private toggleCapturedDomain(domain: string): void {
    if (!domain || this.adBusy || this.automaticModuleSaved || FeatureModules.protectsRule(domain, false)) { return; }
    if (this.captureSelection.includes(domain)) {
      this.captureSelection = this.captureSelection.filter((selected: string): boolean => selected !== domain);
    } else if (this.captureSelection.length < FeatureModuleSetting.MAX_DOMAINS) {
      this.captureSelection = this.captureSelection.concat(domain);
    } else {
      this.adNotice = `最多可选 ${FeatureModuleSetting.MAX_DOMAINS} 个域名。`;
    }
  }

  private resetCapturedSelection(): void {
    this.autoSelectionEpoch++;
    this.autoSelecting = false;
    this.captureSelection = [];
    this.catalogMatches = [];
  }

  private async autoSelectCapturedDomains(): Promise<void> {
    if (this.autoSelecting || this.adBusy || this.automaticModuleSaved || this.recordingHomeSample ||
      this.retestId.length > 0 || this.latestReviewRows().length === 0) { return; }
    const epoch = this.autoSelectionEpoch;
    const captureId = this.capture.currentCaptureId();
    this.autoSelecting = true;
    this.adNotice = '';
    try {
      const settings = await SettingsService.load();
      const catalog = await CaptureAdCatalog.load();
      if (epoch !== this.autoSelectionEpoch || captureId !== this.capture.currentCaptureId()) { return; }
      const configured = FeatureModules.normalizedDomains(settings.forceDirectSites.concat(settings.forceProxySites));
      const rows = this.latestReviewRows();
      const excluded = new Set<string>();
      if (rows === this.openingSample && !this.awaitingHomeSample) {
        for (const row of this.capture.snapshot(false)) {
          excluded.add(FeatureModules.destinationDomain(row.destination));
        }
      }
      const observed = new Set<string>();
      for (const row of rows) {
        if (row.interrupted || (this.selectedApp.length > 0 && row.app !== this.selectedApp)) { continue; }
        const domain = FeatureModules.destinationDomain(row.destination);
        if (!domain) { continue; }
        if (this.routeKind(row) === 'blocked') { excluded.add(domain); }
        else if (!row.failed) { observed.add(domain); }
      }
      const builtIn: string[] = [];
      const listed: string[] = [];
      for (const domain of observed) {
        if (excluded.has(domain) || FeatureModules.protectsRule(domain, false) || catalog?.excludes(domain) ||
          configured.some((host: string): boolean => FeatureModules.matchesSuffix(domain, host))) { continue; }
        if (catalog?.matches(domain)) { listed.push(domain); }
        else if (FeatureModules.knownAdSignal(domain).length > 0) { builtIn.push(domain); }
      }
      this.catalogMatches = listed;
      const candidates = builtIn.concat(listed);
      const additions = candidates.filter((domain: string): boolean => !this.captureSelection.includes(domain))
        .slice(0, FeatureModuleSetting.MAX_DOMAINS - this.captureSelection.length);
      this.captureSelection = this.captureSelection.concat(additions);
      this.refresh();
      const message = additions.length > 0 ? `已自动选中 ${additions.length} 个候选`
        : candidates.length > 0 ? '没有新增候选' : '未匹配到可自动选中的域名';
      this.adNotice = message + (catalog === null ? '。GitHub 规则库暂不可用，本次使用内置特征。' : '。');
    } catch (_error) {
      if (epoch === this.autoSelectionEpoch) { this.adNotice = '自动选择未完成，请重试。'; }
    } finally {
      if (epoch === this.autoSelectionEpoch) { this.autoSelecting = false; }
    }
  }

  private generateCapturedModule(): void {
    if (this.adBusy || this.autoSelecting || this.automaticModuleSaved || this.captureSelection.length === 0) { return; }
    if (this.recording) { this.toggle(true); }
    const rows = this.latestReviewRows();
    const observed = new Set(rows.filter((row: RouteLogRecord): boolean => !row.interrupted)
      .map((row: RouteLogRecord): string => FeatureModules.destinationDomain(row.destination)));
    const chosen = this.captureSelection.filter((host: string): boolean =>
      observed.has(host) && !FeatureModules.protectsRule(host, false));
    if (chosen.length === 0) { this.adNotice = '请双击本次采集的域名进行选择。'; return; }
    if (!this.automaticModuleId) {
      this.createAutomaticDraft(this.automaticModuleDomains, AdStartupReview.appScope(rows, this.selectedApp), rows);
    }
    this.saveAutomaticModule(chosen);
  }

  private async saveAutomaticModule(chosen: string[]): Promise<void> {
    if (this.adBusy || this.automaticModuleSaved || chosen.length === 0) { return; }
    this.adBusy = true;
    const id = this.automaticModuleId;
    const rules = chosen.map((domain: string): FeatureModulePresetRule => new FeatureModulePresetRule(domain, false, true));
    this.automaticReadyRules = rules.length;
    this.adNotice = '';
    try {
      await SettingsService.init(getContext(this) as Context);
      const settings = await SettingsService.load();
      const knownName = settings.appRoutingCustomApps?.find((app): boolean => app.bundleName === this.detectedApp)?.label ?? '';
      const target = this.targetName.trim() || knownName.trim() || this.detectedApp.trim() || this.appNameHint;
      if (target.length > 0) {
        this.automaticModuleTitle = target.slice(0, FeatureModuleSetting.MAX_TITLE - 3) + '去广告';
      }
      const details = new FeatureModuleSetting();
      details.origin = 'capture';
      details.description = `从采集记录中选择的 ${rules.length} 条精确域名规则。`;
      const saved = await RouteLogAdRules.create(id, this.automaticModuleTitle, [], rules, '', details);
      if (!saved) {
        // Persist the same card when an earlier attempt changed memory but failed to flush.
        if ((await SettingsService.load()).featureModules[id] === undefined) {
          this.adNotice = '模块未保存，请检查是否已达模块数量上限。';
          return;
        }
        await SettingsService.flushNow();
      }
      this.automaticModuleSaved = true;
    } catch (_error) {
      this.adNotice = '保存未确认，可重试创建。';
    } finally {
      this.adBusy = false;
    }
  }

  private showAutomaticModule(): void {
    if (!this.automaticModuleSaved) { return; }
    AppStorage.setOrCreate('captured_feature_module_id', this.automaticModuleId);
    this.getUIContext().getRouter().back();
  }

  private startAutomaticRetest(): void {
    const id = this.automaticModuleId;
    if (!this.automaticModuleEnabled || this.adBusy || this.recording) { return; }
    this.retestId = id;
    this.toggle(true);
  }

  private async toggleAutomaticModule(): Promise<void> {
    const enabled = !this.automaticModuleEnabled;
    if (this.automaticModuleSaved && await this.setRetestModuleEnabled(this.automaticModuleId, enabled)) {
      this.automaticModuleEnabled = enabled;
    }
  }

  private async setRetestModuleEnabled(id: string, enabled: boolean): Promise<boolean> {
    if (!id || this.adBusy || this.recording || this.retestChecking) { return false; }
    this.adBusy = true;
    try {
      let accepted = false;
      await SettingsService.patchSettings((settings: AppSettings): boolean => {
        const module = FeatureModules.list(settings.featureModules).find((item: FeatureModule): boolean => item.id === id);
        const state = settings.featureModules[id];
        if (module === undefined || state === undefined || (enabled &&
          (settings.proxyMode === 'direct' || settings.proxyMode === 'global' || FeatureModules.effectiveRules(module, state).length === 0))) {
          return false;
        }
        accepted = true;
        if (state.enabled === enabled) { return false; }
        state.enabled = enabled;
        state.updatedAt = Date.now();
        return true;
      });
      if (!accepted) { this.adNotice = '无法启用模块，请确认规则模式和可用规则。'; return false; }
      const applied = await FeatureRuleApply.save(true, 'ad-capture-retest');
      this.adNotice = applied.message;
      if (applied.pending) { return false; }
      if (!enabled) {
        this.retestResult = '已停用该模块。';
        this.retestHits = [];
      }
      return true;
    } catch (_error) {
      this.adNotice = '模块状态未确认，请重试。';
      return false;
    } finally {
      this.adBusy = false;
    }
  }

  private async finishRetest(rows: RouteLogRecord[]): Promise<void> {
    const captureId = this.capture.currentCaptureId();
    const ownerId = this.retestCaptureId;
    this.retestChecking = true;
    this.retestResult = '正在核对规则命中…';
    this.retestHits = [];
    const observations = this.filteredRows(rows, true);
    this.retestDomainCount = observations.length;
    this.retestRows.replace(observations);
    const streamOpened = this.capture.hasOpenedStream();
    const incomplete = rows.some((row: RouteLogRecord): boolean => row.interrupted) || this.capture.omittedCount(false) > 0;
    try {
      const settings = await SettingsService.load();
      if (ownerId !== this.retestCaptureId) { return; }
      if (captureId !== this.capture.currentCaptureId()) {
        this.resetRetestResult();
        this.retestResult = '已开始另一轮采集，本次复测已结束。';
        return;
      }
      const state = settings.featureModules[this.retestId];
      const module = FeatureModules.list(settings.featureModules).find((item: FeatureModule): boolean => item.id === this.retestId);
      if (state?.enabled !== true || module === undefined) {
        this.retestResult = '模块未启用。请返回模块开启后再复测。';
        return;
      }
      const rules = FeatureModules.effectiveRules(module, state);
      if (rules.length === 0) {
        this.retestResult = '模块当前没有可用规则，无法判定命中。';
        return;
      }
      const labels = rules.slice(0, 3).map((rule: FeatureModulePresetRule): string =>
        (rule.suffix ? '*.' : '') + rule.domain);
      this.retestRules = labels.join('、') + (rules.length > 3 ? ` 等 ${rules.length} 条` : '');
      if (settings.proxyMode === 'direct' || settings.proxyMode === 'global') {
        this.retestResult = '当前连接模式不应用模块规则，无法判定命中。';
        return;
      }
      if (['saving', 'applying', 'pending', 'unsaved'].includes(this.applyStatus)) {
        this.retestResult = '当前 VPN 的规则应用状态未确认，无法判定模块命中。';
        return;
      }
      const hit = new Set<string>();
      const byRule = new Map<string, AdRetestHit>();
      const passed = new Set<string>();
      const unresolved = new Set<string>();
      const seen = new Set<string>();
      for (const row of rows) {
        const domain = FeatureModules.destinationDomain(row.destination);
        if (row.interrupted || !domain || !rules.some((rule: FeatureModulePresetRule): boolean =>
          FeatureModules.ruleMatches(rule, domain))) { continue; }
        seen.add(domain);
        const origin = this.routeKind(row) === 'blocked' ? RouteLogAdRules.locate(settings, row.destination, row.rule) : null;
        if (origin?.moduleId === this.retestId) {
          hit.add(domain);
          const key = `${domain}|${row.rule}`;
          const entry = byRule.get(key);
          if (entry === undefined) { byRule.set(key, new AdRetestHit(domain, row)); }
          else { entry.add(row); }
        } else if (this.routeKind(row) === 'blocked') { unresolved.add(domain); }
        else if (!row.failed) { passed.add(domain); }
      }
      this.retestHits = Array.from(byRule.values()).sort((a: AdRetestHit, b: AdRetestHit): number =>
        (b.last - b.first) - (a.last - a.first) || b.count - a.count);
      let linkResult = `规则命中 · VPN 日志观察到 ${seen.size} 个覆盖域名，${hit.size} 个命中拦截，${passed.size} 个仍通过。`;
      if (seen.size === 0) {
        if (!streamOpened) { linkResult = '本次日志流未连接，无法判定规则命中。'; }
        else if (observations.length > 0) { linkResult = `VPN 日志记录 ${observations.length} 个域名，模块命中 0 个。`; }
        else if (rows.some((row: RouteLogRecord): boolean => !row.interrupted)) {
          linkResult = '本次有连接记录，但没有可识别的域名。';
        } else { linkResult = '本次日志流已连接，但没有记录到连接。'; }
      }
      if (unresolved.size > 0) {
        linkResult += ` 另有 ${unresolved.size} 个域名出现拦截，来源未归到本模块。`;
      }
      if (incomplete) { linkResult += ' 采集记录不完整。'; }
      this.completedRetestId = ownerId;
      this.retestResult = linkResult + (state.fastDnsReject ? ' 已开启 DNS 快速拒绝，连接日志无法确认 DNS 命中。' : '');
    } catch (_error) {
      if (captureId === this.capture.currentCaptureId() && ownerId === this.retestCaptureId) {
        this.retestResult = '无法读取复测结果，请重试。';
      }
    } finally {
      this.retestChecking = false;
    }
  }

  private async saveRetestObservation(): Promise<void> {
    if (this.adBusy || this.retestCaptureId === 0 || (!this.observedAd && !this.observedStartup)) { return; }
    const moduleId = this.retestId;
    const ad = this.observedAd;
    const startup = this.observedStartup;
    this.adBusy = true;
    try {
      let found = false;
      await SettingsService.patchSettings((settings: AppSettings): boolean => {
        const state = settings.featureModules[moduleId];
        if (state === undefined) { return false; }
        found = true;
        state.retestAd = ad;
        state.retestStartup = startup;
        state.retestAt = Date.now();
        return true;
      });
      if (!found) { this.adNotice = '模块已移除。'; return; }
      await SettingsService.flushNow();
      this.adNotice = '本次体验已保存到模块。';
    } catch (_error) {
      this.adNotice = '体验记录保存未确认，请重试。';
    } finally {
      this.adBusy = false;
    }
  }

  private resetRetestResult(): void {
    this.completedRetestId = 0;
    this.observedAd = 0;
    this.observedStartup = 0;
    this.retestResult = '';
    this.retestHits = [];
    this.retestRules = '';
    this.retestDomainCount = 0;
    this.retestRows.replace([]);
  }

  private discardOwnedRetest(): void {
    if (this.retestCaptureId === 0 || this.capture.currentCaptureId() !== this.retestCaptureId) { return; }
    analyzedQuickCapture = this.retestCaptureId;
    const running = this.capture.enabled();
    this.retestCaptureId = 0;
    if (running) { this.capture.discardCurrent(); }
  }

  private returnToRetestModule(): void {
    AppStorage.setOrCreate('captured_feature_module_id', this.retestId);
    this.getUIContext().getRouter().back();
  }

  private cancelQuickCapture(): void {
    if (this.retestChecking || (this.capture.currentCaptureId() !== this.retestCaptureId &&
      (this.retestId.length > 0 || this.capture.currentCaptureId() === lastRetestCaptureId))) { return; }
    analyzedQuickCapture = this.capture.currentCaptureId();
    this.capture.discardCurrent();
    this.resetCapturedSelection();
    this.automaticModuleDomains = [];
    this.recordingHomeSample = false;
    this.retestCaptureId = 0;
    this.resetRetestResult();
    this.resetModuleSelection();
    this.adNotice = '已取消本次采集。';
    this.refresh();
  }

  private statusText(): string {
    if (this.phase === 'open') { return this.recordingHomeSample ? '采集中 · 切回目标 APP 首页并浏览'
      : this.retestId.length > 0 ? '正在复测 · 请打开目标 APP'
        : '打开目标 App，广告结束后回来'; }
    if (!this.recording && this.capture.timedOut()) { return '采集完成'; }
    if (this.phase === 'connecting') { return '正在连接日志流…'; }
    if (this.phase === 'waiting') { return '等待 VPN 连接'; }
    if (this.phase === 'paused') { return 'VPN 已断开，日志已暂停'; }
    if (this.phase === 'retrying') {
      if (this.logFailure === 'controller') { return '内核暂未响应，正在重试…'; }
      if (this.logFailure === 'handshake') { return '日志连接未建立，正在重试…'; }
      return '采集中断，正在重连…';
    }
    return '';
  }

  private captureStatus(): string {
    if (!this.recording) { return this.statusText(); }
    if (this.retestId.length > 0 && !this.capture.hasOpenedStream()) {
      return this.statusText() + ' · 日志就绪后再打开目标 App';
    }
    return this.quickCapture ? this.statusText() + ' · ' + this.secondsLeft + ' 秒'
      : this.statusText() + ' · ' + this.remainingMinutes + ' 分钟';
  }

  private routeKind(row: RouteLogRecord): string {
    if (row.route === 'REJECT' || row.route.endsWith('[REJECT]')
      || row.route === 'REJECT-DROP' || row.route.endsWith('[REJECT-DROP]')) { return 'blocked'; }
    if (row.failed) { return 'failed'; }
    if (row.route === 'DIRECT' || row.route.endsWith('[DIRECT]')) { return 'direct'; }
    return 'proxy';
  }

  private routeLabel(row: RouteLogRecord): string {
    switch (this.routeKind(row)) {
      case 'failed': return '连接失败';
      case 'direct': return '直连';
      case 'blocked': return '已拦截';
      default: return row.route === 'GLOBAL' ? '全局代理' : '代理';
    }
  }

  private timeLabel(ms: number): string {
    const date = new Date(ms);
    return `${String(date.getHours()).padStart(2, '0')}:${String(date.getMinutes()).padStart(2, '0')}:${String(date.getSeconds()).padStart(2, '0')}`;
  }

  private appOptions(): SelectOption[] {
    return ['全部应用'].concat(this.apps).map((app: string): SelectOption => ({ value: app }));
  }

  private setRouteFilter(value: string): void {
    this.routeFilter = value;
    this.refresh();
  }

  private async openAdPicker(domain: string): Promise<void> {
    if (this.adBusy) { return; }
    try {
      await SettingsService.init(getContext(this) as Context);
      const saved = (await SettingsService.load()).featureModules;
      if (this.addedView || this.selectingModule) { return; }
      this.adModules = FeatureModules.list(saved).map((module: FeatureModule): LogAdModuleOption => {
        const option = new LogAdModuleOption();
        option.id = module.id;
        option.title = module.title;
        option.active = saved[module.id]?.enabled === true;
        return option;
      });
      this.adModuleIndex = 0;
      this.adDomain = domain;
    } catch (_error) {
      this.adNotice = '无法读取功能模块，请重试。';
    }
  }

  private async addAdDomain(): Promise<void> {
    const selected = this.adModules[this.adModuleIndex];
    if (this.adBusy || this.adDomain.length === 0 || selected === undefined) { return; }
    this.adBusy = true;
    this.adNotice = '正在保存规则…';
    try {
      const result = await RouteLogAdRules.add(selected.id, this.adDomain, !selected.active);
      this.adNotice = result.message;
      if (result.change !== null) {
        this.adUndo = result.change;
        this.adDomain = '';
      }
    } catch (_error) {
      this.adNotice = '添加未完成，请重试。';
    } finally {
      this.adBusy = false;
    }
  }

  private async undoAdDomain(): Promise<void> {
    const change = this.adUndo;
    if (this.adBusy || change === null) { return; }
    this.adBusy = true;
    this.adNotice = '正在撤销…';
    try {
      this.adNotice = await RouteLogAdRules.undo(change);
      this.adUndo = null;
      if (this.addedView) { await this.loadAdCollection(); }
    } catch (_error) {
      this.adNotice = '撤销未完成，请重试。';
    } finally {
      this.adBusy = false;
    }
  }

  private toggleAdCollection(): void {
    if (this.adBusy) { return; }
    this.adDomain = '';
    this.resetModuleSelection();
    this.addedView = !this.addedView;
    if (this.addedView) { this.loadAdCollection(); }
  }

  private resetModuleSelection(): void {
    const wasSelecting = this.selectingModule;
    this.selectingModule = false;
    this.manualCandidatesOnly = false;
    this.moduleDomains = [];
    this.moduleTitle = '';
    this.includeSubdomains = false;
    if (wasSelecting) { this.refresh(); }
  }

  private startModuleSelection(): void {
    if (this.adBusy) { return; }
    this.adDomain = '';
    this.selectingModule = true;
    this.detailDomain = '';
    this.moduleTitle = '';
    this.includeSubdomains = false;
    this.refresh();
  }

  private selectModuleDomain(domain: string, checked: boolean): void {
    if (this.adBusy || domain.length === 0 || (checked && FeatureModules.protectsRule(domain, this.includeSubdomains))) { return; }
    const selected = this.moduleDomains.includes(domain);
    if (checked === selected) { return; }
    if (!checked) {
      this.moduleDomains = this.moduleDomains.filter((selected: string): boolean => selected !== domain);
    } else if (this.moduleDomains.length < FeatureModuleSetting.MAX_DOMAINS) {
      this.moduleDomains = this.moduleDomains.concat(domain);
    } else {
      this.adNotice = `每个模块最多可选择 ${FeatureModuleSetting.MAX_DOMAINS} 个域名。`;
    }
  }

  private onModuleCreated(): void {
    if (!this.previewOpened) { return; }
    this.previewOpened = false;
    this.resetModuleSelection();
    this.adNotice = '模块已生成，可回到功能模块查看。';
  }

  private selectVisibleCandidates(): void {
    const selected: string[] = [];
    let available = 0;
    for (let index = 0; index < this.results.totalCount(); index++) {
      const host = this.results.getData(index).domain;
      if (!host || FeatureModules.protectsRule(host, this.includeSubdomains) || selected.includes(host)) { continue; }
      available++;
      if (selected.length < FeatureModuleSetting.MAX_DOMAINS) { selected.push(host); }
    }
    this.moduleDomains = selected;
    if (available > selected.length) { this.adNotice = `已选择前 ${selected.length} 个域名，可用搜索缩小范围。`; }
  }

  private setCaptureScope(include: boolean): void {
    this.includeSubdomains = include;
    if (!include) { return; }
    const count = this.moduleDomains.length;
    this.moduleDomains = this.moduleDomains.filter((domain: string): boolean => !FeatureModules.protectsRule(domain, true));
    if (this.moduleDomains.length !== count) { this.adNotice = '已移除扩大范围后会覆盖播放服务的域名。'; }
  }

  private openCapturePreview(): void {
    const title = this.moduleTitle.trim();
    if (this.adBusy || title.length === 0 || this.moduleDomains.length === 0) { return; }
    const params = new ModuleImportParams();
    params.mode = 'capture';
    params.title = title;
    params.text = this.moduleDomains.map((domain: string): string =>
      FeatureModuleWorkspace.ruleLine(new FeatureModulePresetRule(domain, this.includeSubdomains, true))).join('\n');
    this.previewOpened = true;
    this.getUIContext().getRouter().pushUrl({ url: 'pages/FeatureModuleImportPage', params: params })
      .catch((): void => { this.previewOpened = false; this.adNotice = '无法打开规则预览。'; });
  }

  private async loadAdCollection(): Promise<void> {
    this.collectionLoading = true;
    try {
      await SettingsService.init(getContext(this) as Context);
      this.collection = RouteLogAdRules.collection(await SettingsService.load());
      this.filterAdCollection();
    } catch (_error) {
      this.adNotice = '无法读取已加入的规则，请重试。';
    } finally {
      this.collectionLoading = false;
    }
  }

  private filterAdCollection(): void {
    const query = this.collectionQuery.trim().toLowerCase();
    const rows = this.collection.filter((entry: LogAdCollectionEntry): boolean =>
      entry.domain.includes(query) || entry.title.toLowerCase().includes(query));
    this.collectionCount = rows.length;
    this.addedRows.replace(rows);
  }

  private async removeAdEntry(entry: LogAdCollectionEntry): Promise<void> {
    if (this.adBusy) { return; }
    this.adBusy = true;
    let confirmed = false;
    try {
      const reply = await promptAction.showDialog({
        title: '撤销这条拦截',
        message: `从「${entry.title}」移除 ${entry.domain}？`,
        buttons: [{ text: '取消', color: $r('app.color.ui_text_secondary') },
          { text: '撤销规则', color: $r('app.color.ui_text_blue') }]
      });
      if (reply.index !== 1) { return; }
      confirmed = true;
      this.adNotice = await RouteLogAdRules.remove(entry);
      if (this.adUndo?.moduleId === entry.moduleId && this.adUndo?.domain === entry.domain) { this.adUndo = null; }
      await this.loadAdCollection();
    } catch (_error) {
      if (confirmed) { this.adNotice = '撤销未完成，请重试。'; }
    } finally {
      this.adBusy = false;
    }
  }

  private async inspectBlockedRule(row: RouteLogRecord, expectedModuleId: string = ''): Promise<void> {
    if (this.adBusy) { return; }
    this.adBusy = true;
    try {
      await SettingsService.init(getContext(this) as Context);
      const settings = await SettingsService.load();
      const origin = RouteLogAdRules.locate(settings, row.destination, row.rule);
      if (expectedModuleId && origin?.moduleId !== expectedModuleId) {
        this.adNotice = '规则来源已变化，请重新复测。';
        return;
      }
      const buttons: promptAction.Button[] = [
        { text: '关闭', color: $r('app.color.ui_text_secondary') }
      ];
      if (origin !== null) {
        if (origin.preset) { buttons.push({ text: '查看预设', color: $r('app.color.ui_text_blue') }); }
        buttons.push({ text: origin.preset ? '停用这条' : '移除此条', color: $r('app.color.ui_text_blue') });
      }
      const description = origin === null ? '当前模块中未找到对应规则。'
        : `当前设置匹配「${origin.title}」的${origin.preset ? '预设规则' : '采集域名'} ${origin.domain}。`
          + (origin.suffix ? '\n此操作会停用该域名及其子域名的这条规则。' : '');
      const coverage = RouteLogAdRules.remainingCoverage(settings, row.destination);
      const coverageText = coverage.length > 0 ? '\n当前覆盖模块：' + coverage.join('、') : '';
      const answer = await promptAction.showDialog({
        title: '拦截规则',
        message: `${row.rule}\n${description}${coverageText}`,
        buttons
      });
      if (origin === null || answer.index < 1) { return; }
      if (answer.index === 1 && origin.preset) {
        await this.getUIContext().getRouter().pushUrl({
          url: 'pages/FeatureModulePresetsPage',
          params: { moduleId: origin.moduleId, ruleDomain: origin.domain, ruleSuffix: origin.suffix }
        });
      } else if (answer.index === (origin.preset ? 2 : 1)) {
        const result = await RouteLogAdRules.disableMatched(origin, row.destination, row.rule);
        this.adNotice = result.message;
        if (result.changed) {
          if (expectedModuleId) {
            this.retestHits = this.retestHits.filter((entry: AdRetestHit): boolean => entry.row.rule !== row.rule);
          }
          this.pendingApplyDestination = result.pending ? row.destination : '';
          if (this.adUndo?.moduleId === origin.moduleId && this.adUndo?.domain === origin.domain) { this.adUndo = null; }
          if (this.addedView) { await this.loadAdCollection(); }
        }
      }
    } catch (_error) {
      this.adNotice = '无法查看规则来源，请重试。';
    } finally {
      this.adBusy = false;
    }
  }

  private async retryRuleApply(): Promise<void> {
    if (this.adBusy) { return; }
    this.adBusy = true;
    try {
      const result = await RouteLogAdRules.applyPending();
      this.adNotice = result.message;
      if (!result.pending) {
        const destination = this.pendingApplyDestination;
        this.pendingApplyDestination = '';
        const coverage = destination.length > 0
          ? RouteLogAdRules.remainingCoverage(await SettingsService.load(), destination) : [];
        if (coverage.length > 0) { this.adNotice += ` 当前设置中，「${coverage.join('」「')}」仍有规则覆盖此域名。`; }
      }
    } catch (_error) {
      this.adNotice = '暂时无法确认规则状态。';
    } finally {
      this.adBusy = false;
    }
  }

  @Builder
  AdCollection() {
    TextInput({ text: this.collectionQuery, placeholder: '搜索已加入的域名或模块' })
      .height(40).width('100%').fontSize(13).backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
      .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
      .onChange((value: string): void => { this.collectionQuery = value; this.filterAdCollection(); })
    if (this.collectionLoading) {
      Text('正在读取已加入的域名…').fontSize(12).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
    } else if (this.collectionCount === 0) {
      Text(this.collectionQuery.trim().length > 0 ? '没有符合搜索条件的域名。' : '手动加入模块的域名会显示在这里。')
        .fontSize(12).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
    } else {
      List({ space: 6 }) {
        LazyForEach(this.addedRows, (entry: LogAdCollectionEntry) => {
          ListItem() {
            Row({ space: 8 }) {
              Column({ space: 4 }) {
                Text(entry.domain).fontSize(13).width('100%').fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
                Text(entry.title + (FeatureModules.protectsPlayback(entry.domain) ? ' · 播放保护'
                  : entry.enabled ? ' · 已开启' : ' · 已关闭')).fontSize(11).width('100%')
                  .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
              }.layoutWeight(1)
              Button('撤销').height(32).fontSize(12).enabled(!this.adBusy)
                .accessibilityText('撤销 ' + entry.domain)
                .onClick((): void => { this.removeAdEntry(entry); })
            }.width('100%').padding(10).borderRadius(TunBoxGeometry.cardRadius)
              .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
          }
        }, (entry: LogAdCollectionEntry): string => `${entry.moduleId}|${entry.domain}|${entry.enabled}`)
      }.width('100%').layoutWeight(1).scrollBar(BarState.Auto)
    }
  }

  private adSelectOptions(): SelectOption[] {
    return this.adModules.map((module: LogAdModuleOption): SelectOption =>
      ({ value: module.title + (module.active ? ' · 已开启' : ' · 已关闭') }));
  }

  @Builder
  AdPicker() {
    Column({ space: 6 }) {
      Text(this.adDomain).width('100%').fontSize(13).fontWeight(FontWeight.Medium)
        .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
      Select(this.adSelectOptions()).selected(this.adModuleIndex)
        .value(this.adSelectOptions()[this.adModuleIndex].value)
        .width('100%').enabled(!this.adBusy).accessibilityText('选择去广告模块')
        .onSelect((index: number): void => { this.adModuleIndex = index; })
      Row({ space: 8 }) {
        Button('取消').height(34).enabled(!this.adBusy).onClick((): void => { this.adDomain = ''; })
        Button(this.adModules[this.adModuleIndex].active ? '加入并应用' : '加入并开启')
          .height(34).layoutWeight(1).enabled(!this.adBusy)
          .onClick((): void => { this.addAdDomain(); })
      }.width('100%')
    }.width('100%').padding(10).borderRadius(TunBoxGeometry.cardRadius)
      .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
  }

  @Builder
  FilterMenu() {
    Menu() {
      MenuItem({ content: '全部连接' }).selectIcon(true).selected(this.routeFilter === '')
        .onClick((): void => this.setRouteFilter(''))
      MenuItem({ content: '代理' }).selectIcon(true).selected(this.routeFilter === 'proxy')
        .onClick((): void => this.setRouteFilter('proxy'))
      MenuItem({ content: '直连' }).selectIcon(true).selected(this.routeFilter === 'direct')
        .onClick((): void => this.setRouteFilter('direct'))
      MenuItem({ content: '已拦截' }).selectIcon(true).selected(this.routeFilter === 'blocked')
        .onClick((): void => this.setRouteFilter('blocked'))
      MenuItem({ content: '连接失败' }).selectIcon(true).selected(this.routeFilter === 'failed')
        .onClick((): void => this.setRouteFilter('failed'))
    }
  }

  @Builder
  LogMenu() {
    Menu() {
      if (!this.recording && this.retestId.length === 0) {
        MenuItem({ content: '手动采集' }).onClick((): void => this.toggle(true, true))
        MenuItem({ content: '指定 APP 名称' }).onClick((): void => { this.showTargetName = !this.showTargetName; })
      }
      if (this.recording || this.retestId.length === 0) {
        MenuItem({ content: this.recording ? '提前结束' : '开始 10 分钟采集' })
          .onClick((): void => this.toggle())
      }
      if (this.recording && this.quickCapture) {
        MenuItem({ content: '取消本次采集' }).onClick((): void => this.cancelQuickCapture())
      }
      MenuItem({ content: '清空日志' }).enabled(!this.adBusy && !this.retestChecking &&
        !(this.retestId.length > 0 && this.recording) && (this.hasRecords || this.marks.length > 0))
        .onClick((): void => this.clearAdLogs())
      MenuItem({ content: this.showLogDetails ? '返回简洁列表' : '高级日志' }).enabled(!this.recording && !this.selectingModule)
        .onClick((): void => {
          this.showLogDetails = !this.showLogDetails;
          this.detailDomain = '';
          if (!this.showLogDetails) { this.selectMark(0); this.suspectedOnly = false; this.allCaptures = false; }
          this.refresh();
        })
      if (this.showLogDetails) { MenuItem({ content: '筛选', builder: this.FilterMenu }) }
    }
  }

  @Builder
  AutomaticModuleResult() {
    Column({ space: 8 }) {
      Text(this.automaticModuleSaved ? (this.automaticModuleEnabled ? '模块已启用' : '模块已生成')
        : this.adBusy ? '正在生成模块…' : `已选 ${this.captureSelection.length} 个广告域名`)
        .width('100%').fontSize(16).fontWeight(FontWeight.Bold).fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
      Text(this.automaticModuleSaved ? this.automaticModuleTitle + ' · ' + this.automaticReadyRules + ' 条规则'
        : '双击域名选择或取消')
        .width('100%').fontSize(13).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      if (this.automaticModuleSaved) {
        Button(this.automaticModuleEnabled ? '停用模块' : '启用模块').height(44).width('100%').enabled(!this.adBusy)
          .backgroundColor(TunBoxColors.primaryFor(this.themeRevision)).onClick((): void => { this.toggleAutomaticModule(); })
        Row({ space: 8 }) {
          Button('查看模块').height(36).layoutWeight(1).enabled(!this.adBusy).onClick((): void => this.showAutomaticModule())
          if (this.automaticModuleEnabled) {
            Button('复测拦截').height(36).layoutWeight(1).enabled(!this.adBusy).onClick((): void => this.startAutomaticRetest())
          }
        }.width('100%')
      } else if (!this.adBusy) {
        Row({ space: 8 }) {
          Button(this.autoSelecting ? '匹配中…' : '自动选择').height(44).layoutWeight(1)
            .backgroundColor(TunBoxColors.primaryLightFor(this.themeRevision))
            .fontColor(TunBoxColors.primaryFor(this.themeRevision))
            .enabled(this.domainCount > 0 && !this.autoSelecting)
            .onClick((): void => { this.autoSelectCapturedDomains(); })
          Button('生成模块').height(44).layoutWeight(1).backgroundColor(TunBoxColors.primaryFor(this.themeRevision))
            .enabled(this.captureSelection.length > 0 && !this.autoSelecting)
            .onClick((): void => this.generateCapturedModule())
        }.width('100%')
      }
    }.width('100%').padding(14).borderRadius(TunBoxGeometry.cardRadius)
      .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
  }

  @Builder
  LiveCaptureDomains() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text(`域名 ${this.domainCount} · 广告候选 ${this.visibleAdCandidates}`)
          .fontSize(13).fontWeight(FontWeight.Medium).layoutWeight(1)
          .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
        if (this.detailDomain.length > 0) {
          Button('返回域名列表').height(36).fontSize(12).onClick((): void => { this.detailDomain = ''; this.refresh(); })
        }
      }.width('100%')
      if (this.domainCount === 0) {
        Text(this.recording ? '暂无域名，捕获连接后会在这里显示。' : '本次未记录到域名。')
          .width('100%').padding(14).fontSize(13).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
          .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision)).borderRadius(TunBoxGeometry.cardRadius)
      } else {
        List({ space: 6 }) {
          LazyForEach(this.results, (group: AdLogGroup) => {
            ListItem() {
              Column({ space: 6 }) {
                Row({ space: 8 }) {
                  Text(group.latest.interrupted ? '采集曾中断' : group.domain).layoutWeight(1).fontSize(13).maxLines(2)
                    .fontColor(this.captureDomainHasAdText(group.domain) ? TunBoxColors.danger
                      : TunBoxTextColors.primaryFor(this.themeRevision))
                  if (!group.latest.interrupted) {
                    Text(this.captureSelection.includes(group.domain) ? (this.catalogMatches.includes(group.domain) ? '已选 · 规则库' : '已选')
                      : FeatureModules.protectsRule(group.domain, false) ? '业务保护'
                        : this.catalogMatches.includes(group.domain) ? '规则库命中'
                          : this.captureDomainRank(group.domain) === 2 ? '广告特征'
                            : this.captureDomainHasAdText(group.domain) ? '疑似广告'
                              : this.captureDomainRank(group.domain) === 1 ? '待核实' : '其他连接')
                      .fontSize(11).fontColor(this.captureSelection.includes(group.domain) ? TunBoxColors.primaryFor(this.themeRevision)
                        : this.captureDomainHasAdText(group.domain) ? TunBoxColors.danger : TunBoxTextColors.secondaryFor(this.themeRevision))
                  }
                }.width('100%').gesture(TapGesture({ count: 2 }).onAction((): void => this.toggleCapturedDomain(group.domain)))
                if (this.captureEvidence(group.domain).length > 0) {
                  Text(this.captureEvidence(group.domain)).fontSize(11).width('100%')
                    .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
                }
                if (this.compactDetails && !group.latest.interrupted) {
                  Row({ space: 6 }) {
                    Text(this.timeLabel(group.latest.receivedAt) + ' · ' + group.summary())
                      .fontSize(11).layoutWeight(1).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
                    if (this.detailDomain.length === 0 && group.count() > 1) {
                      Button('明细').height(32).fontSize(11)
                        .onClick((): void => { this.detailDomain = group.domain; this.refresh(); })
                    }
                  }.width('100%')
                  if (this.detailDomain.length > 0 && group.latest.rule.length > 0) {
                    Text(group.latest.rule).width('100%').fontSize(11).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
                  }
                }
              }.width('100%').padding(11).borderRadius(10)
                .backgroundColor(this.captureSelection.includes(group.domain) ? TunBoxColors.primaryLightFor(this.themeRevision)
                  : TunBoxColors.surfaceCard(this.themeRevision))
            }
          }, (group: AdLogGroup): string => `${group.latest.id}|${this.captureDomainRank(group.domain)}`)
        }.width('100%').layoutWeight(1).scrollBar(BarState.Auto)
      }
    }.width('100%').layoutWeight(1)
  }

  @Builder
  CaptureScopeButton(title: string, all: boolean) {
    Button(title, { type: ButtonType.Normal }).height(30).fontSize(12)
      .padding({ left: 12, right: 12 }).borderRadius(10)
      .fontColor(this.selectedMarkId === 0 && this.allCaptures === all ? TunBoxColors.textOnPrimaryFor(this.themeRevision)
        : TunBoxTextColors.secondaryFor(this.themeRevision))
      .backgroundColor(this.selectedMarkId === 0 && this.allCaptures === all ? TunBoxColors.primaryFor(this.themeRevision)
        : TunBoxColors.surfaceCard(this.themeRevision))
      .accessibilityText(title + '记录')
      .onClick((): void => {
        this.allCaptures = all;
        if (this.selectedMarkId > 0) { this.selectMark(0); } else { this.refresh(); }
      })
  }

  @Builder
  MarkedRouteButton(label: string, route: string) {
    Button(label, { type: ButtonType.Normal }).height(30).fontSize(11).layoutWeight(1)
      .backgroundColor(!this.suspectedOnly && this.routeFilter === route ? TunBoxColors.primaryFor(this.themeRevision)
        : TunBoxColors.surfaceCard(this.themeRevision))
      .fontColor(!this.suspectedOnly && this.routeFilter === route ? TunBoxColors.textOnPrimaryFor(this.themeRevision)
        : TunBoxTextColors.secondaryFor(this.themeRevision))
      .onClick((): void => { this.suspectedOnly = false; this.setRouteFilter(route); })
  }

  @Builder
  IncidentMarks() {
    if (this.canMark) {
      Row({ space: 6 }) {
        Button('刚遇到广告', { type: ButtonType.Normal }).height(32).fontSize(12).layoutWeight(1)
          .enabled(!this.adBusy && !this.selectingModule)
          .onClick((): void => this.markIncident('广告'))
        Button('正片刚卡顿', { type: ButtonType.Normal }).height(32).fontSize(12).layoutWeight(1)
          .enabled(!this.adBusy && !this.selectingModule)
          .onClick((): void => this.markIncident('卡顿'))
      }.width('100%')
    }
    if (this.marks.length > 0) {
      Select(this.markOptions()).selected(this.markIndex()).value(this.markLabel(this.selectedMark()))
        .width('100%').enabled(!this.selectingModule)
        .accessibilityText('选择广告或卡顿标记')
        .onSelect((index: number): void => this.selectMark(this.marks[index - 1]?.id ?? 0))
    }
    if (this.selectedMarkId > 0) {
      Text('标记前 20 秒、后 10 秒').fontSize(11).width('100%')
        .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
      Row({ space: 6 }) {
        this.MarkedRouteButton('全部走向', '')
        this.MarkedRouteButton('已拦截', 'blocked')
        this.MarkedRouteButton('直连', 'direct')
      }.width('100%')
    }
  }

  @Builder
  LogRow(row: RouteLogRecord, domain: string) {
    Column({ space: 5 }) {
      Row({ space: 8 }) {
        Text(domain)
          .fontSize(14).fontWeight(FontWeight.Medium).layoutWeight(1)
          .fontColor(this.captureDomainHasAdText(domain) ? TunBoxColors.danger : TunBoxTextColors.primaryFor(this.themeRevision))
        Text(this.routeLabel(row))
          .fontSize(11).fontWeight(FontWeight.Medium)
          .fontColor(row.failed ? TunBoxColors.danger : TunBoxColors.primaryFor(this.themeRevision))
      }.width('100%').alignItems(VerticalAlign.Center)
      Row({ space: 8 }) {
        Column({ space: 4 }) {
          Text(`${this.timeLabel(row.receivedAt)}${row.app.length > 0 ? ' · ' + row.app : ''}`)
            .fontSize(11).fontColor(TunBoxTextColors.secondaryFor(this.themeRevision)).width('100%')
          if ((this.detailDomain.length > 0 || this.routeKind(row) === 'blocked') && row.rule.length > 0) {
            Text(row.rule).fontSize(11).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
              .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
          }
          if (FeatureModules.protectsPlayback(domain)) {
            Text('播放保护').fontSize(11).width('100%')
              .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
          } else if (FeatureModules.adSignal(row.destination).length > 0) {
            Text(FeatureModules.adSignal(row.destination))
              .fontSize(11).width('100%').fontColor(TunBoxColors.primaryFor(this.themeRevision))
          }
        }.layoutWeight(1)
        if (this.selectingModule && !FeatureModules.protectsRule(domain, this.includeSubdomains)) {
          Checkbox({ name: domain })
            .select(this.moduleDomains.includes(domain))
            .enabled(!this.adBusy)
            .accessibilityText('选择 ' + domain)
            .onChange((checked: boolean): void => this.selectModuleDomain(domain, checked))
        } else if (!this.selectingModule && this.routeKind(row) === 'blocked' && row.rule.length > 0) {
          Button('规则来源').height(30).fontSize(12).enabled(!this.adBusy)
            .accessibilityText('查看 ' + domain + ' 的拦截规则')
            .onClick((): void => { this.inspectBlockedRule(row); })
        } else if (!this.selectingModule && !FeatureModules.protectsPlayback(domain)) {
          Button('加入').height(30).fontSize(12).enabled(!this.adBusy)
            .accessibilityText('加入 ' + domain)
            .onClick((): void => { this.openAdPicker(domain); })
        }
      }.width('100%')
    }
    .width('100%').padding(12).borderRadius(TunBoxGeometry.cardRadius)
    .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
  }

  @Builder
  ModuleSelection() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text('已选 ' + this.moduleDomains.length + ' 个域名').fontSize(13).fontWeight(FontWeight.Bold).layoutWeight(1)
          .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
        Button('全选当前').height(36).fontSize(11).enabled(!this.adBusy && !this.recording && this.domainCount > 0)
          .onClick((): void => { this.selectVisibleCandidates(); })
        Button('清空选择').height(36).fontSize(11).enabled(this.moduleDomains.length > 0)
          .onClick((): void => { this.moduleDomains = []; })
      }.width('100%')
      Row({ space: 8 }) {
        Text(this.includeSubdomains ? '拦截域名及子域名' : '仅拦截所选域名').fontSize(12).layoutWeight(1)
          .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        Toggle({ type: ToggleType.Switch, isOn: this.includeSubdomains })
          .accessibilityText('同时拦截子域名')
          .selectedColor(TunBoxColors.primaryFor(this.themeRevision))
          .onChange((include: boolean): void => { this.setCaptureScope(include); })
      }.width('100%')
      TextInput({ text: this.moduleTitle, placeholder: '模块名称' }).height(38).width('100%')
        .maxLength(FeatureModuleSetting.MAX_TITLE).enabled(!this.adBusy)
        .onChange((value: string): void => { this.moduleTitle = value; })
      Row({ space: 8 }) {
        Button('取消').height(34).enabled(!this.adBusy).onClick((): void => this.resetModuleSelection())
        Button('预览模块规则').height(40).layoutWeight(1)
          .enabled(!this.adBusy && this.moduleTitle.trim().length > 0 && this.moduleDomains.length > 0)
          .backgroundColor(TunBoxColors.primaryFor(this.themeRevision))
          .onClick((): void => { this.openCapturePreview(); })
      }.width('100%')
    }.width('100%').padding(10).borderRadius(TunBoxGeometry.cardRadius)
      .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
  }

  @Builder
  LogFeed() {
    TextInput({ text: this.keyword, placeholder: '筛选域名' })
      .height(40).width('100%').fontSize(13)
      .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
      .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
      .onChange((value: string): void => { this.keyword = value; this.refresh(); })
    if (this.adDomain.length > 0) {
      this.AdPicker()
    } else if (this.selectingModule) {
      this.ModuleSelection()
    }
    Row() {
      if (this.apps.length > 0) {
        Select(this.appOptions())
          .selected(this.selectedApp.length === 0 ? 0 : this.apps.indexOf(this.selectedApp) + 1)
          .value(this.selectedApp || '全部应用')
          .accessibilityText('按应用筛选')
          .onSelect((index: number): void => {
            this.selectedApp = index > 0 ? this.apps[index - 1] : '';
            this.refresh();
          })
      }
      if (this.routeFilter.length > 0) {
        Button('清除出站筛选').fontSize(11).height(30)
          .onClick((): void => this.setRouteFilter(''))
      }
      Blank()
      if (this.domainCount > 0 && !this.selectingModule && this.adDomain.length === 0
        && this.detailDomain.length === 0) {
        Button('多选生成').fontSize(11).height(30).enabled(!this.adBusy)
          .onClick((): void => this.startModuleSelection())
      }
    }.width('100%')

    if (this.detailDomain.length > 0) {
      Row({ space: 8 }) {
        Button('返回域名列表').height(30).fontSize(11).onClick((): void => {
          this.detailDomain = '';
          this.refresh();
        })
        Text(this.detailDomain).fontSize(12).layoutWeight(1).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }.width('100%')
    }

    if (this.count > 0) {
      List({ space: 6 }) {
        LazyForEach(this.results, (group: AdLogGroup) => {
          ListItem() {
            if (group.latest.interrupted) {
              Text(this.timeLabel(group.latest.receivedAt) + ' · 采集中断，期间记录可能缺失')
                .width('100%').padding(10).fontSize(12)
                .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
            } else {
              Column() {
                this.LogRow(group.latest, group.domain)
                if (group.count() > 1 && !this.selectingModule) {
                  Button(group.summary() + ' · 查看明细').height(30).fontSize(11)
                    .onClick((): void => {
                      this.detailDomain = group.domain;
                      this.refresh();
                    })
                }
              }.width('100%')
            }
          }
        }, (group: AdLogGroup): string => `${group.latest.id}|${group.summary()}|${this.detailDomain}`)
      }.layoutWeight(1).width('100%').scrollBar(BarState.Auto)
    } else {
      Text(this.selectedMarkId > 0 ? '该时段暂无符合筛选条件的记录。'
        : !this.hasRecords ? '开始采集后，到目标 APP 播放，再回来查看域名。'
        : this.suspectedOnly && this.keyword.length === 0 && this.routeFilter.length === 0
          ? '暂无疑似广告域名，可关闭筛选查看全部域名。'
        : this.keyword.length > 0 || this.selectedApp.length > 0 || this.routeFilter.length > 0
        ? '没有符合筛选条件的记录'
        : this.recording ? '暂无经过 TunboxSub 的新连接'
          : this.allCaptures ? '暂无日志记录' : '本次没有记录')
        .width('100%').textAlign(TextAlign.Center).padding({ top: 30 }).fontSize(13)
        .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
    }
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      Column()
        .width('100%').height('100%')
        .linearGradient({ angle: 180,
          colors: [[TunBoxColors.bgGradientStart(this.themeRevision), 0.0],
            [TunBoxColors.bgGradientEnd(this.themeRevision), 1.0]] })
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])

      Column() {
        TopNavBar({ title: this.retestId.length > 0 ? '拦截复测' : '广告采集', hasBack: true }) {
          Row({ space: 6 }) {
            if (!this.recording && !this.automaticModuleSaved) {
              Button(this.retestId.length > 0 ? '开始复测' : '重新采集')
                .fontSize(12).height(38).backgroundColor(TunBoxColors.primaryFor(this.themeRevision))
                .enabled(!this.adBusy && !this.retestChecking).onClick((): void => this.toggle(true))
            }
            Button({ type: ButtonType.Circle }) {
              Image($r('app.media.ic_more')).width(18).height(18)
                .fillColor(TunBoxTextColors.primaryFor(this.themeRevision))
            }
            .width(36).height(36).backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
            .accessibilityText('更多日志操作')
            .bindMenu(this.LogMenu)
          }
        }
        Column({ space: 10 }) {
          if (this.recording) {
            Text(this.captureStatus()).width('100%').fontSize(14)
              .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
          }

          if (this.quickCapture && !this.manualQuick && !this.recordingHomeSample && this.retestId.length === 0) {
            this.AutomaticModuleResult()
          }
          if (this.showTargetName && !this.automaticModuleSaved) {
            TextInput({ text: this.targetName, placeholder: 'APP 名称（选填，如中国联通）' }).maxLength(33)
              .onChange((value: string): void => { this.targetName = value; })
          }
          if (this.awaitingHomeSample && !this.recording && this.retestId.length === 0) {
            Button('补采首页对照').height(40).width('100%').enabled(!this.adBusy)
              .onClick((): void => { this.toggle(true, false, true); })
          }
          if (this.retestId.length > 0) {
            Text(this.retestResult || '开始后重新打开目标 App，观察开屏广告。复测会统计当前模块覆盖域名的命中结果。')
              .fontSize(13).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
            if (!this.recording && this.retestResult.length > 0 && !this.retestChecking && this.retestCaptureId > 0
              && this.completedRetestId === this.retestCaptureId) {
              Column({ space: 6 }) {
                Text('实际体验').fontSize(13).fontWeight(FontWeight.Medium).width('100%')
                  .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
                Row({ space: 8 }) {
                  Select([{ value: '广告 · 未记录' }, { value: '广告已消失' }, { value: '广告仍出现' }])
                    .selected(this.observedAd).layoutWeight(1).height(36).accessibilityText('记录开屏广告结果')
                    .onSelect((index: number): void => { this.observedAd = index; })
                  Select([{ value: '启动 · 未记录' }, { value: '启动正常' }, { value: '启动变慢' }])
                    .selected(this.observedStartup).layoutWeight(1).height(36).accessibilityText('记录启动速度')
                    .onSelect((index: number): void => { this.observedStartup = index; })
                }.width('100%')
                if (this.observedAd > 0 || this.observedStartup > 0) {
                  Button('保存体验').height(34).fontSize(12).width('100%').enabled(!this.adBusy)
                    .onClick((): void => { this.saveRetestObservation(); })
                }
              }.width('100%')
            }
            if (!this.recording && this.retestResult.length > 0) {
              if (this.retestRules.length > 0) {
                Text('复测规则 · ' + this.retestRules).fontSize(12).width('100%')
                  .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
              }
              Row({ space: 8 }) {
                Button(this.observedStartup === 2 ? '撤回本次拦截' : '停用模块').height(40).layoutWeight(1)
                  .enabled(!this.adBusy && !this.retestChecking)
                  .onClick((): void => { this.setRetestModuleEnabled(this.retestId, false); })
                Button('返回模块').height(40).layoutWeight(1).enabled(!this.adBusy)
                  .onClick((): void => this.returnToRetestModule())
              }.width('100%')
              if (this.retestHits.length > 0) {
                Text('启动卡顿时，可停用一条命中规则后重新复测。')
                  .fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
                List({ space: 6 }) {
                  ForEach(this.retestHits, (entry: AdRetestHit) => {
                    ListItem() {
                      Row({ space: 8 }) {
                        Column({ space: 4 }) {
                          Text(entry.domain).fontSize(14).width('100%')
                            .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
                          Text(`命中 ${entry.count} 次 · ${this.timeLabel(entry.first)}` +
                            (entry.count > 1 ? `–${this.timeLabel(entry.last)}` : ''))
                            .fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
                          if (entry.count > 1) {
                            Text(entry.timing()).fontSize(12).width('100%')
                              .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
                          }
                        }.layoutWeight(1)
                        Button('查看规则').height(36).fontSize(12).enabled(!this.adBusy)
                          .onClick((): void => { this.inspectBlockedRule(entry.row, this.retestId); })
                      }.width('100%').padding(10).borderRadius(10)
                        .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
                    }
                  }, (entry: AdRetestHit): string => `${entry.domain}|${entry.row.rule}`)
                }.width('100%').layoutWeight(1)
              } else if (this.retestDomainCount > 0 && !this.showLogDetails) {
                Text('本轮 VPN 日志中的域名').fontSize(14).fontWeight(FontWeight.Medium).width('100%')
                  .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
                List({ space: 6 }) {
                  LazyForEach(this.retestRows, (entry: AdLogGroup) => {
                    ListItem() {
                      Column({ space: 4 }) {
                        Text(entry.domain).fontSize(14).width('100%')
                          .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
                        Text(entry.summary() + ' · ' + this.timeLabel(entry.latest.receivedAt))
                          .fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
                      }.width('100%').padding(10).borderRadius(10)
                        .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
                    }
                  }, (entry: AdLogGroup): string => `${entry.domain}|${entry.latest.id}`)
                }.width('100%').layoutWeight(1)
              }
            }
          }
          if (this.hasRecords && this.quickCapture && !this.showLogDetails && this.retestId.length === 0) {
            Button(this.compactDetails ? '收起采集明细' : '查看采集明细', { type: ButtonType.Normal })
              .height(36).fontSize(12).width('100%').enabled(!this.adBusy)
              .onClick((): void => { this.compactDetails = !this.compactDetails; this.detailDomain = ''; this.refresh(); })
          }
          if (this.showLogDetails) {
            Row({ space: 6 }) {
              if (!this.addedView) {
                this.CaptureScopeButton('本次', false)
                this.CaptureScopeButton('全部', true)
                Button(this.selectingModule && this.manualCandidates.length > 0
                  ? (this.manualCandidatesOnly ? '显示所有域名' : '只看候选') : '疑似广告', { type: ButtonType.Normal }).height(30).fontSize(12)
                  .padding({ left: 8, right: 8 }).borderRadius(10)
                  .backgroundColor(this.suspectedOnly ? TunBoxColors.primaryFor(this.themeRevision)
                    : TunBoxColors.surfaceCard(this.themeRevision))
                  .fontColor(this.suspectedOnly ? TunBoxColors.textOnPrimaryFor(this.themeRevision)
                    : TunBoxTextColors.secondaryFor(this.themeRevision))
                  .onClick((): void => {
                    if (this.selectingModule && this.manualCandidates.length > 0) {
                      this.manualCandidatesOnly = !this.manualCandidatesOnly;
                      this.refresh();
                      return;
                    }
                    this.suspectedOnly = !this.suspectedOnly;
                    if (this.suspectedOnly && this.selectedMarkId > 0) { this.routeFilter = ''; }
                    this.refresh();
                  })
              }
              Blank()
              Button(this.addedView ? '返回采集' : '已加入', { type: ButtonType.Normal }).height(30).fontSize(12)
                .padding({ left: 9, right: 9 }).borderRadius(10)
                .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
                .fontColor(TunBoxColors.primaryFor(this.themeRevision)).enabled(!this.adBusy)
                .onClick((): void => this.toggleAdCollection())
            }.width('100%')
            if (!this.addedView) { this.IncidentMarks() }
          }
          if (this.adNotice.length > 0 || this.applyStatus === 'pending' || this.applyStatus === 'unsaved') {
            Row({ space: 8 }) {
              Text(this.adNotice.length > 0 ? this.adNotice
                : this.applyStatus === 'unsaved' ? '规则保存未确认' : '规则已保存，待应用').fontSize(11).layoutWeight(1)
                .fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
              if (this.applyStatus === 'pending' || this.applyStatus === 'unsaved') {
                Button('重试应用').height(32).enabled(!this.adBusy).onClick((): void => { this.retryRuleApply(); })
              }
              if (this.adUndo !== null) {
                Button('撤销').height(32).enabled(!this.adBusy).onClick((): void => { this.undoAdDomain(); })
              }
            }.width('100%')
          }
          if (this.showLogDetails) {
            if (this.addedView) {
              this.AdCollection()
            } else {
              this.LogFeed()
            }
          } else if (this.quickCapture && !this.manualQuick && this.retestId.length === 0 && !this.recordingHomeSample) {
            this.LiveCaptureDomains()
          }
        }
        .width('100%').layoutWeight(1)
        .padding({ left: TunBoxGeometry.pagePadding, right: TunBoxGeometry.pagePadding, top: 8, bottom: 16 })
      }
      .width('100%').height('100%')
    }
    .width('100%').height('100%')
  }
}

import { http } from '@kit.NetworkKit';
import { preferences } from '@kit.ArkData';
import { AppInfo } from '../utils/AppInfo';
import { AppProxyRoute } from './AppProxyRoute';

const REPOSITORY = 'yhxi/tunboxsub';
const RELEASES_API = 'https://api.github.com/repos/' + REPOSITORY + '/releases';
const DOWNLOAD_BASE = 'https://github.com/' + REPOSITORY + '/releases/download/';
const MAX_HAP_BYTES = 128 * 1024 * 1024;
const RELEASE_TAG = /^v\d{1,6}(?:\.\d{1,6}){2,7}$/;
const AUTO_CHECK_INTERVAL_MS = 6 * 60 * 60 * 1000;
const AUTO_RETRY_INTERVAL_MS = 5 * 60 * 1000;

interface GitHubAsset {
  name: string;
  state: string;
  size: number;
  digest: string;
  browser_download_url: string;
}

interface GitHubRelease {
  tag_name: string;
  body: string;
  html_url: string;
  draft: boolean;
  assets: GitHubAsset[];
}

export class UpdateAsset {
  version: string = '';
  fileName: string = '';
  url: string = '';
  size: number = 0;
  digest: string = '';
  notes: string = '';
  releaseUrl: string = '';
}

export class UpdateCheckResult {
  succeeded: boolean = false;
  asset: UpdateAsset | null = null;
  message: string = '';
}

export class AutomaticUpdateResult {
  asset: UpdateAsset | null = null;
  nextCheckMs: number = AUTO_CHECK_INTERVAL_MS;
}

export class UpdateChecker {
  private static autoChecking: boolean = false;
  private static nextAutomaticAttemptAt: number = 0;
  private static checking: Promise<UpdateCheckResult> | null = null;

  static async checkAutomatically(context: Context): Promise<AutomaticUpdateResult> {
    const result = new AutomaticUpdateResult();
    if (UpdateChecker.autoChecking) { return result; }
    UpdateChecker.autoChecking = true;
    try {
      const store = await preferences.getPreferences(context, 'tunbox_update');
      const now = Date.now();
      const last = await store.get('lastAutomaticCheck', 0) as number;
      if (last <= now && now - last < AUTO_CHECK_INTERVAL_MS) {
        result.nextCheckMs = AUTO_CHECK_INTERVAL_MS - (now - last);
        return result;
      }
      if (now < UpdateChecker.nextAutomaticAttemptAt) {
        result.nextCheckMs = UpdateChecker.nextAutomaticAttemptAt - now;
        return result;
      }
      const checked = await UpdateChecker.check();
      result.asset = checked.asset;
      if (!checked.succeeded) {
        UpdateChecker.nextAutomaticAttemptAt = Date.now() + AUTO_RETRY_INTERVAL_MS;
        result.nextCheckMs = AUTO_RETRY_INTERVAL_MS;
        return result;
      }
      UpdateChecker.nextAutomaticAttemptAt = 0;
      await store.put('lastAutomaticCheck', Date.now());
      await store.flush();
      return result;
    } catch (error) {
      result.nextCheckMs = AUTO_RETRY_INTERVAL_MS;
      return result;
    } finally {
      UpdateChecker.autoChecking = false;
    }
  }

  static check(): Promise<UpdateCheckResult> {
    if (UpdateChecker.checking !== null) { return UpdateChecker.checking; }
    const task = UpdateChecker.fetchUpdate().finally((): void => { UpdateChecker.checking = null; });
    UpdateChecker.checking = task;
    return task;
  }

  private static async fetchUpdate(): Promise<UpdateCheckResult> {
    const result = new UpdateCheckResult();
    let newest: UpdateAsset | null = null;
    try {
      const stable = await UpdateChecker.requestRelease('/latest');
      if (stable.responseCode === 200 && typeof stable.result === 'string') {
        newest = UpdateChecker.selectAsset([JSON.parse(stable.result) as GitHubRelease]);
      }
      // GitHub 的 latest 不包含测试版。正式版不存在或没有新版时查询带预发布的列表。
      const resp = stable.responseCode === 404 || stable.responseCode === 200
        ? await UpdateChecker.requestRelease('?per_page=30') : stable;
      if (resp.responseCode !== 200) {
        if (newest !== null && UpdateChecker.compare(newest.version, AppInfo.version()) > 0) {
          result.succeeded = true;
          result.asset = newest;
          return result;
        }
        result.message = resp.responseCode === 403 || resp.responseCode === 429
          ? 'GitHub 暂时限制了请求，请稍后重试' : `检查更新失败（HTTP ${resp.responseCode}）`;
        return result;
      }
      if (typeof resp.result !== 'string') { throw new Error('Invalid release response'); }
      const releases = JSON.parse(resp.result) as GitHubRelease[];
      if (!Array.isArray(releases)) { throw new Error('Invalid release response'); }
      const candidate = UpdateChecker.selectAsset(releases);
      result.succeeded = true;
      const latest = newest === null || (candidate !== null && UpdateChecker.compare(candidate.version, newest.version) > 0)
        ? candidate : newest;
      if (latest === null) {
        result.message = 'GitHub 暂无可校验的 HAP';
      } else if (UpdateChecker.compare(latest.version, AppInfo.version()) > 0) {
        result.asset = latest;
      } else {
        result.message = '当前已是最新版本';
      }
      return result;
    } catch (error) {
      if (newest !== null && UpdateChecker.compare(newest.version, AppInfo.version()) > 0) {
        result.succeeded = true;
        result.asset = newest;
      } else {
        result.message = '检查更新失败，请确认能访问 GitHub 后重试';
      }
      return result;
    }
  }

  private static async requestRelease(suffix: string): Promise<http.HttpResponse> {
    const req = http.createHttp();
    try {
      return await req.request(RELEASES_API + suffix, {
        method: http.RequestMethod.GET,
        header: { 'User-Agent': 'TunboxSub', 'Accept': 'application/vnd.github+json' },
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 10000,
        readTimeout: 15000,
        maxLimit: 2 * 1024 * 1024,
        usingCache: false,
        usingProxy: AppProxyRoute.requestProxy()
      });
    } finally {
      req.destroy();
    }
  }

  private static selectAsset(releases: GitHubRelease[]): UpdateAsset | null {
    let latest: UpdateAsset | null = null;
    if (!Array.isArray(releases)) { throw new Error('Invalid release list'); }
    for (const release of releases) {
      if (release === null || release.draft !== false || typeof release.tag_name !== 'string'
        || !RELEASE_TAG.test(release.tag_name) || !Array.isArray(release.assets)) { continue; }
      const version = release.tag_name.substring(1);
      if (latest !== null && UpdateChecker.compare(version, latest.version) <= 0) { continue; }
      const preferredName = `TunboxSub-${version}-unsigned.hap`;
      const legacyName = `TunBox-${version}-unsigned.hap`;
      for (const file of release.assets) {
        if (file === null || (file.name !== preferredName && file.name !== legacyName) || file.state !== 'uploaded'
          || !Number.isSafeInteger(file.size) || file.size <= 0 || file.size > MAX_HAP_BYTES
          || typeof file.digest !== 'string' || !/^sha256:[0-9a-f]{64}$/i.test(file.digest)
          || file.browser_download_url !== `${DOWNLOAD_BASE}${release.tag_name}/${file.name}`) { continue; }
        latest = new UpdateAsset();
        latest.version = version;
        latest.fileName = file.name;
        latest.url = file.browser_download_url;
        latest.size = file.size;
        latest.digest = file.digest.substring(7).toLowerCase();
        latest.notes = typeof release.body === 'string' ? release.body.trim().slice(0, 4000) : '';
        const releaseUrl = `https://github.com/${REPOSITORY}/releases/tag/${release.tag_name}`;
        latest.releaseUrl = release.html_url === releaseUrl ? release.html_url : releaseUrl;
        if (file.name === preferredName) { break; }
      }
    }
    return latest;
  }

  static compare(a: string, b: string): number {
    const left = a.split('.');
    const right = b.split('.');
    for (let i = 0; i < Math.max(left.length, right.length); i++) {
      const difference = Number(left[i] ?? '0') - Number(right[i] ?? '0');
      if (difference !== 0) { return difference; }
    }
    return 0;
  }
}

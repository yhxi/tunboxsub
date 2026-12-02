import { http } from '@kit.NetworkKit';
import { AppProxyRoute } from './AppProxyRoute';
import { GitHubAdRuleImport } from './GitHubAdRuleImport';

const INDEX_URL = 'https://hahapkpk.github.io/loon-index/data.js';
const SOURCE_URL = 'https://raw.githubusercontent.com/ifflagged/Romeo/main/';
const INDEX_LIMIT = 6 * 1024 * 1024;

interface LoonIndexItem {
  p?: string;
  n?: string;
  g?: string;
  a?: string;
  d?: string;
  al?: string;
  c?: string;
  t?: string;
  q?: string;
  dep?: number;
}

interface LoonIndexData {
  entries?: LoonIndexItem[];
}

export class LoonPluginEntry {
  readonly url: string;
  readonly title: string;
  readonly app: string;
  readonly author: string;
  readonly summary: string;
  readonly channel: string;
  readonly updated: string;
  readonly searchText: string;

  constructor(url: string, item: LoonIndexItem) {
    this.url = url;
    this.title = LoonPluginIndex.label(item.n, 80) || LoonPluginIndex.label(item.g, 80) || '未命名插件';
    this.app = LoonPluginIndex.label(item.g, 80) || this.title;
    this.author = LoonPluginIndex.label(item.a, 56);
    this.summary = LoonPluginIndex.label(item.d, 240);
    this.channel = item.c === 'Official' ? '作者发布' : item.c === 'Beta' ? '测试版' : '主线';
    this.updated = LoonPluginIndex.label(item.t, 40);
    const updatedAt = Date.parse(this.updated);
    this.searchText = [this.title, this.app, this.author, this.summary, LoonPluginIndex.label(item.al, 160),
      LoonPluginIndex.label(item.p, 260)].join(' ').toLowerCase();
    if (!Number.isFinite(updatedAt)) { this.updated = ''; }
  }
}

export class LoonPluginIndex {
  private static cached: LoonPluginEntry[] = [];
  private static fetchedAt: number = 0;

  static label(value: string | undefined, limit: number): string {
    return typeof value === 'string' ? value.trim().slice(0, limit) : '';
  }

  static parse(body: string): LoonPluginEntry[] {
    const wrapper = /^\s*window\.LOON_DATA\s*=\s*([\s\S]+?);?\s*$/.exec(body);
    if (wrapper === null) { throw new Error('模块目录的格式已变更。'); }
    const data = JSON.parse(wrapper[1]) as LoonIndexData;
    if (!Array.isArray(data?.entries) || data.entries.length > 20000) {
      throw new Error('模块目录的条目无法读取。');
    }
    const seen = new Set<string>();
    const entries: LoonPluginEntry[] = [];
    for (const item of data.entries) {
      const path = item?.p;
      if (typeof path !== 'string' || !/^Modules\/Loon\/.+\.(?:lpx|plugin)$/i.test(path) ||
        item.dep === 1 || item.q === 'bad' || item.q === 'empty') { continue; }
      const url = GitHubAdRuleImport.rawUrl(SOURCE_URL + path.split('/')
        .map((part: string): string => encodeURIComponent(part)).join('/'));
      if (url.length === 0 || seen.has(url)) { continue; }
      seen.add(url);
      entries.push(new LoonPluginEntry(url, item));
    }
    entries.sort((a: LoonPluginEntry, b: LoonPluginEntry): number => b.updated.localeCompare(a.updated));
    return entries;
  }

  static search(entries: LoonPluginEntry[], query: string, grouped: boolean): LoonPluginEntry[] {
    const terms = query.trim().toLowerCase().split(/\s+/).filter((word: string): boolean => word.length > 0);
    const results = entries.filter((entry: LoonPluginEntry): boolean =>
      terms.every((term: string): boolean => entry.searchText.includes(term)));
    if (!grouped) { return results; }
    const apps = new Set<string>();
    return results.filter((entry: LoonPluginEntry): boolean => {
      const key = entry.app.toLowerCase();
      if (apps.has(key)) { return false; }
      apps.add(key);
      return true;
    });
  }

  static async load(refresh: boolean = false): Promise<LoonPluginEntry[]> {
    if (!refresh && LoonPluginIndex.cached.length > 0 && Date.now() - LoonPluginIndex.fetchedAt < 30 * 60 * 1000) {
      return LoonPluginIndex.cached;
    }
    const request = http.createHttp();
    try {
      const reply = await request.request(INDEX_URL, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 8000,
        readTimeout: 15000,
        maxLimit: INDEX_LIMIT,
        usingProxy: AppProxyRoute.requestProxy()
      });
      if (reply.responseCode !== 200 || typeof reply.result !== 'string') {
        throw new Error('暂时无法读取在线目录。');
      }
      const entries = LoonPluginIndex.parse(reply.result);
      if (entries.length === 0) { throw new Error('在线目录暂无可读条目。'); }
      LoonPluginIndex.cached = entries;
      LoonPluginIndex.fetchedAt = Date.now();
      return entries;
    } finally {
      request.destroy();
    }
  }
}

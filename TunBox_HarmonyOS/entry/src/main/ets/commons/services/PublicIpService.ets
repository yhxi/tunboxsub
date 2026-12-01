import { http } from '@kit.NetworkKit';
import { AppProxyRoute } from './AppProxyRoute';
import { util } from '@kit.ArkTS';
import { PublicIpInfo } from '../models/PublicIpInfo';
import { AppLogger } from '../utils/AppLogger';

const TAG = 'PublicIp';

const IP_ENDPOINT = 'https://api64.ipify.org?format=json';
const LOCATION_ENDPOINT = 'https://ipwho.is/';
const MAX_RESPONSE_BYTES = 64 * 1024;

export interface CountryDef {
  code: string;
  nameZh: string;
  flagEmoji: string;
  keywords: string[];
}

/** 国家关键词表（与 upstream node_country_policy 的识别词一致的核心子集） */
export const COUNTRY_TABLE: CountryDef[] = [
  { code: 'HK', nameZh: '香港', flagEmoji: '🇭🇰', keywords: ['香港', 'hong kong', 'hongkong', 'hk'] },
  { code: 'TW', nameZh: '台湾', flagEmoji: '🇹🇼', keywords: ['台湾', '台灣', 'taiwan', 'tw'] },
  { code: 'JP', nameZh: '日本', flagEmoji: '🇯🇵', keywords: ['日本', 'japan', 'jp'] },
  { code: 'SG', nameZh: '新加坡', flagEmoji: '🇸🇬', keywords: ['新加坡', '狮城', 'singapore', 'sg'] },
  { code: 'US', nameZh: '美国', flagEmoji: '🇺🇸', keywords: ['美国', '美國', 'united states', 'usa', 'us'] },
  { code: 'KR', nameZh: '韩国', flagEmoji: '🇰🇷', keywords: ['韩国', '韓國', 'korea', 'kr'] },
  { code: 'DE', nameZh: '德国', flagEmoji: '🇩🇪', keywords: ['德国', '德國', 'germany', 'de'] },
  { code: 'GB', nameZh: '英国', flagEmoji: '🇬🇧', keywords: ['英国', '英國', 'united kingdom', 'uk', 'gb'] },
  { code: 'MY', nameZh: '马来西亚', flagEmoji: '🇲🇾', keywords: ['马来西亚', 'malaysia', 'my'] },
  { code: 'TH', nameZh: '泰国', flagEmoji: '🇹🇭', keywords: ['泰国', 'thailand', 'th'] },
  { code: 'VN', nameZh: '越南', flagEmoji: '🇻🇳', keywords: ['越南', 'vietnam', 'vn'] },
  { code: 'PH', nameZh: '菲律宾', flagEmoji: '🇵🇭', keywords: ['菲律宾', 'philippines', 'ph'] }
];

export class NodeCountryPolicy {
  /** 从节点名识别国家（小写包含匹配，与 upstream 顺序一致：先匹配中文关键词再英文） */
  static detect(nodeName: string): CountryDef {
    const lower = nodeName.toLowerCase();
    for (const c of COUNTRY_TABLE) {
      for (const k of c.keywords) {
        if (lower.includes(k)) {
          return c;
        }
      }
    }
    return { code: 'XX', nameZh: '其他', flagEmoji: '🌐', keywords: [] };
  }

  /** 展示名规整（对应 node_display_policy.dart）：去协议前缀/线路数字之外的冗余 */
  static displayName(nodeName: string): string {
    return nodeName.replace(/^(ssr?|ss|vmess|trojan)\s*[:|]\s*/i, '').trim();
  }

  /** 排序：按国家表顺序，再按名称（对应 upstream 节点排序） */
  static compare(a: string, b: string): number {
    const ca = COUNTRY_TABLE.findIndex((c) => c.code === NodeCountryPolicy.detect(a).code);
    const cb = COUNTRY_TABLE.findIndex((c) => c.code === NodeCountryPolicy.detect(b).code);
    if (ca !== cb) {
      return ca - cb;
    }
    return a.localeCompare(b);
  }
}

export class PublicIpService {
  /**
   * 查询当前出口公网 IP。
   *
   * @param trigger 触发来源（只用于日志定位：home-bootstrap / after-connect / retry …）
   */
  static async query(trigger: string = 'unknown', requireProxy: boolean = true,
    isCurrent: () => boolean = (): boolean => true, includeLocation: boolean = false): Promise<PublicIpInfo> {
    const revision = AppProxyRoute.revision();
    const port = requireProxy ? AppProxyRoute.activePort() : 0;
    const current = (): boolean => isCurrent() && revision === AppProxyRoute.revision();
    if (!current()) { return PublicIpInfo.empty(); }
    if (requireProxy && (port <= 0 || !await AppProxyRoute.waitUntilReady(1500))) {
      AppLogger.warn(TAG, `ip query deferred: trigger=${trigger} proxy channel not ready`);
      return PublicIpInfo.empty();
    }
    if (!current()) { return PublicIpInfo.empty(); }
    const data = await PublicIpService.requestJson(IP_ENDPOINT, port, 3500, trigger, 'ipify');
    if (!current()) { return PublicIpInfo.empty(); }
    const result = PublicIpInfo.empty();
    result.ip = PublicIpService.readIp(data);
    if (includeLocation || result.ip.length === 0) {
      // 查询已确认的 IP，避免双栈或出口变化时把另一个 IP 的地区显示到本次结果。
      const location = await PublicIpService.requestJson(LOCATION_ENDPOINT + encodeURIComponent(result.ip),
        port, 3000, trigger, 'ipwho.is');
      if (!current()) { return PublicIpInfo.empty(); }
      const locationIp = PublicIpService.readIp(location);
      if (location !== null && location['success'] === true && locationIp.length > 0
        && (result.ip.length === 0 || result.ip.toLowerCase() === locationIp.toLowerCase())) {
        result.ip = locationIp;
        if (includeLocation) {
          result.country = PublicIpService.textField(location, 'country');
          result.countryCode = PublicIpService.textField(location, 'country_code');
          result.city = PublicIpService.textField(location, 'city');
          const connection = location['connection'] as Record<string, Object> | undefined;
          const timezone = location['timezone'] as Record<string, Object> | undefined;
          if (connection !== undefined && connection !== null) {
            result.isp = PublicIpService.textField(connection, 'isp');
            if (typeof connection['asn'] === 'number') { result.asn = `AS${connection['asn']}`; }
          }
          if (timezone !== undefined && timezone !== null) {
            result.timezone = PublicIpService.textField(timezone, 'id');
          }
        }
      }
    }
    if (result.ip.length > 0) { result.queryTime = Date.now(); }
    return result;
  }

  private static async requestJson(url: string, port: number, timeout: number, trigger: string,
    endpoint: string): Promise<Record<string, Object> | null> {
    const req = http.createHttp();
    const startedAt = Date.now();
    try {
      const response = await req.request(url, {
        method: http.RequestMethod.GET,
        connectTimeout: timeout,
        readTimeout: timeout,
        usingCache: false,
        maxLimit: MAX_RESPONSE_BYTES,
        usingProxy: PublicIpService.proxyOption(port)
      });
      AppLogger.info(TAG, `ip query: trigger=${trigger} endpoint=${endpoint} http=${response.responseCode} `
        + `elapsed=${Date.now() - startedAt}ms`);
      if (response.responseCode !== 200) { return null; }
      const parsed = JSON.parse(PublicIpService.bodyText(response.result)) as Record<string, Object>;
      return parsed !== null && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : null;
    } catch (error) {
      AppLogger.warn(TAG, `ip query failed: trigger=${trigger} endpoint=${endpoint} elapsed=${Date.now() - startedAt}ms`);
      return null;
    } finally {
      req.destroy();
    }
  }

  private static textField(data: Record<string, Object>, key: string): string {
    return typeof data[key] === 'string' ? (data[key] as string).trim() : '';
  }

  private static readIp(data: Record<string, Object> | null): string {
    const ip = data === null ? '' : PublicIpService.textField(data, 'ip');
    return PublicIpService.isPlausibleIp(ip) ? ip : '';
  }

  /** 响应体转字符串（string / ArrayBuffer 两种返回形态都处理，超限返回空）。 */
  private static bodyText(raw: Object | string | ArrayBuffer): string {
    if (typeof raw === 'string') {
      const encoded = util.TextEncoder.create('utf-8').encodeInto(raw);
      return encoded.length > MAX_RESPONSE_BYTES ? '' : raw;
    }
    if (raw instanceof ArrayBuffer) {
      return raw.byteLength > MAX_RESPONSE_BYTES
        ? '' : util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(raw));
    }
    return '';
  }

  /** IP 字面量粗校验（IPv4/IPv6 字符集；不做严格语义校验，交给服务端）。 */
  private static isPlausibleIp(value: string): boolean {
    if (value.length < 3 || value.length > 45) {
      return false;
    }
    return /^[0-9a-fA-F:.]+$/.test(value);
  }

  /** 每次查询固定路由，重试/备用端点也不能随全局状态变化退回直连。 */
  private static proxyOption(port: number): boolean | http.HttpProxy {
    if (port <= 0) { return false; }
    return { host: '127.0.0.1', port: port, exclusionList: [] };
  }
}

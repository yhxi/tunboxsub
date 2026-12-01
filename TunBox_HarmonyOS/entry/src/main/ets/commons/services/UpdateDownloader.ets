import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { common, wantConstant } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { http } from '@kit.NetworkKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { UpdateAsset } from './UpdateChecker';
import { chmodPrivate } from './PrivateFileStore';
import { HapUpdateIdentity } from './HapUpdateIdentity';
import { AppProxyRoute } from './AppProxyRoute';

const RETENTION_MS = 24 * 60 * 60 * 1000;
const MAX_DOWNLOAD_MS = 5 * 60 * 1000;
const STALL_MS = 20 * 1000;
const UPDATE_FILE = /^([0-9]+)-(?:TunboxSub|TunBox)-\d{1,6}(?:\.\d{1,6}){2,7}-unsigned\.hap$/;
const RESUME_FILE = /^resume-[0-9a-f]{64}-(?:TunboxSub|TunBox)-[0-9.]+-unsigned\.hap\.part$/;
const RESTART_TRANSFER = '服务器未接受续传';

export class UpdateDownloadCancellation {
  private cancelled: boolean = false;
  private handler: (() => void) | null = null;

  cancel(): void {
    this.cancelled = true;
    this.handler?.();
  }

  check(): void {
    if (this.cancelled) { throw new Error('已取消下载'); }
  }

  listen(handler: (() => void) | null): void {
    this.handler = handler;
    if (this.cancelled) { handler?.(); }
  }
}

export class UpdateDownloader {
  private static downloading: boolean = false;

  static async findVerified(context: common.UIAbilityContext, asset: UpdateAsset): Promise<string> {
    const dir = `${context.filesDir}/update`;
    UpdateDownloader.removeOldFiles(dir);
    let names: string[];
    try { names = fs.listFileSync(dir); } catch (_error) { return ''; }
    const cutoff = Date.now() - RETENTION_MS;
    const candidates = names.filter((name: string): boolean => {
      const match = UPDATE_FILE.exec(name);
      return match !== null && Number(match[1]) >= cutoff && name.slice(match[1].length + 1) === asset.fileName;
    }).sort((a: string, b: string): number => Number(b.split('-')[0]) - Number(a.split('-')[0]));
    for (const name of candidates) {
      const path = `${dir}/${name}`;
      try {
        await UpdateDownloader.verify(path, asset);
        return path;
      } catch (_error) {
        // A stale, incomplete or replaced package cannot be opened from cache.
        UpdateDownloader.discard(path);
      }
    }
    return '';
  }

  static async download(context: common.UIAbilityContext, asset: UpdateAsset,
    onProgress: (received: number, total: number) => void,
    cancellation: UpdateDownloadCancellation = new UpdateDownloadCancellation()): Promise<string> {
    if (UpdateDownloader.downloading) { throw new Error('已有下载正在进行'); }
    const dir = `${context.filesDir}/update`;
    const name = `${Date.now()}-${asset.fileName}`;
    if (!UPDATE_FILE.test(name)) { throw new Error('安装包文件名无效'); }
    const path = `${dir}/${name}`;
    if (!/^[0-9a-f]{64}$/.test(asset.digest)) { throw new Error('安装包摘要无效'); }
    // The published digest identifies the exact bytes across process and network changes.
    const partial = `${dir}/resume-${asset.digest}-${asset.fileName}.part`;
    UpdateDownloader.downloading = true;
    try {
      if (!fs.accessSync(dir)) { fs.mkdirSync(dir); }
      UpdateDownloader.removeOldFiles(dir);
      let retriedRoute = false;
      let retriedRange = false;
      while (true) {
        let offset = UpdateDownloader.partialSize(partial);
        if (offset > asset.size) { UpdateDownloader.discard(partial); offset = 0; }
        onProgress(offset, asset.size);
        if (offset === asset.size) {
          try {
            await UpdateDownloader.verify(partial, asset);
            break;
          } catch (_error) {
            UpdateDownloader.discard(partial);
            offset = 0;
            onProgress(0, asset.size);
          }
        }
        if (AppProxyRoute.activePort() > 0) { await AppProxyRoute.waitUntilReady(); }
        const revision = AppProxyRoute.revision();
        try {
          await UpdateDownloader.transfer(partial, asset, offset, revision, onProgress, cancellation);
        } catch (error) {
          cancellation.check();
          const reason = (error as Error).message;
          if (reason === RESTART_TRANSFER && !retriedRange) {
            retriedRange = true;
            UpdateDownloader.discard(partial);
            continue;
          }
          if (AppProxyRoute.revision() !== revision && !retriedRoute) { retriedRoute = true; continue; }
          if (reason === RESTART_TRANSFER || reason.includes('HTTP ') || reason.includes('大小')
            || reason.includes('写入')) { UpdateDownloader.discard(partial); }
          throw new Error(reason);
        }
        try {
          await UpdateDownloader.verify(partial, asset);
          break;
        } catch (error) {
          UpdateDownloader.discard(partial);
          if (offset > 0 && !retriedRange) { retriedRange = true; continue; }
          throw new Error((error as Error).message);
        }
      }
      cancellation.check();
      chmodPrivate(partial, 0o600);
      fs.renameSync(partial, path);
      return path;
    } finally {
      UpdateDownloader.downloading = false;
    }
  }

  private static partialSize(path: string): number {
    try { return fs.statSync(path).size; } catch (_error) { return 0; }
  }

  private static async transfer(path: string, asset: UpdateAsset, offset: number, revision: number,
    onProgress: (received: number, total: number) => void, cancellation: UpdateDownloadCancellation): Promise<void> {
    cancellation.check();
    const file = await fs.open(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY
      | (offset > 0 ? fs.OpenMode.APPEND : fs.OpenMode.TRUNC));
    let request: http.HttpRequest | null = null;
    let settled = false;
    let timer = -1;
    try {
      chmodPrivate(path, 0o600);
      const req = http.createHttp();
      request = req;
      await new Promise<void>((resolve, reject): void => {
        const startedAt = Date.now();
        let lastProgressAt = startedAt;
        let received = offset;
        let status = 0;
        let ended = false;
        let rangeConfirmed = offset === 0;
        const fail = (message: string): void => {
          if (settled) { return; }
          settled = true;
          reject(new Error(message));
        };
        const complete = (): void => {
          if (settled || !ended || status === 0) { return; }
          if (!rangeConfirmed) { fail(RESTART_TRANSFER); return; }
          if (received !== asset.size) { fail('下载中断，请重试继续下载'); return; }
          settled = true;
          resolve();
        };
        cancellation.listen((): void => fail('已取消下载'));
        if (settled) { return; }
        timer = setInterval((): void => {
          const now = Date.now();
          if (AppProxyRoute.revision() !== revision) { fail('网络已切换，请重试'); }
          else if (now - lastProgressAt >= STALL_MS || now - startedAt >= MAX_DOWNLOAD_MS) {
            fail('下载无进度，请检查网络后重试');
          }
        }, 500);
        if (offset > 0) {
          req.on('headersReceive', (value: Object): void => {
            const headers = value as Record<string, Object>;
            const key = Object.keys(headers).find((name: string): boolean => name.toLowerCase() === 'content-range');
            if (key !== undefined) {
              rangeConfirmed = String(headers[key]) === `bytes ${offset}-${asset.size - 1}/${asset.size}`;
            }
          });
        }
        req.on('dataReceive', (data: ArrayBuffer): void => {
          if (settled || data.byteLength === 0) { return; }
          if (AppProxyRoute.revision() !== revision) { fail('网络已切换，请重试'); return; }
          if (!rangeConfirmed) { fail(RESTART_TRANSFER); return; }
          if (received + data.byteLength > asset.size) { fail('下载大小与发布信息不符'); return; }
          try {
            if (fs.writeSync(file.fd, data) !== data.byteLength) { fail('下载文件写入不完整'); return; }
            received += data.byteLength;
            lastProgressAt = Date.now();
            onProgress(received, asset.size);
          } catch (_error) {
            fail('下载文件写入失败，请检查剩余空间');
          }
        });
        req.on('dataEnd', (): void => { ended = true; complete(); });
        const headers: Record<string, string> = { 'User-Agent': 'TunboxSub', 'Accept-Encoding': 'identity' };
        if (offset > 0) { headers['Range'] = `bytes=${offset}-`; }
        req.requestInStream(asset.url, {
          method: http.RequestMethod.GET,
          header: headers,
          connectTimeout: 12000,
          readTimeout: MAX_DOWNLOAD_MS,
          usingCache: false,
          usingProxy: AppProxyRoute.requestProxy()
        }).then((code: number): void => {
          if (offset > 0 && (code === 200 || code === 416)) { fail(RESTART_TRANSFER); return; }
          if (code !== (offset > 0 ? 206 : 200)) { fail(`下载失败（HTTP ${code}）`); return; }
          status = code;
          complete();
        }).catch((): void => fail('下载失败，请检查 GitHub 网络后重试'));
      });
    } finally {
      settled = true;
      clearInterval(timer);
      cancellation.listen(null);
      try { request?.destroy(); } catch (_error) { /* The system may already have closed the request. */ }
      await fs.close(file);
    }
  }

  private static async verify(path: string, asset: UpdateAsset): Promise<void> {
    const file = await fs.open(path, fs.OpenMode.READ_ONLY);
    try {
      if ((await fs.stat(file.fd)).size !== asset.size) { throw new Error('下载大小与发布信息不符'); }
      const md = cryptoFramework.createMd('SHA256');
      const buffer = new ArrayBuffer(256 * 1024);
      let received = 0;
      while (received < asset.size) {
        const count = await fs.read(file.fd, buffer);
        if (count === 0 || received + count > asset.size) { throw new Error('HAP 文件不完整'); }
        await md.update({ data: new Uint8Array(buffer, 0, count) });
        received += count;
      }
      const digest = (await md.digest()).data;
      let hex = '';
      for (let i = 0; i < digest.length; i++) { hex += digest[i].toString(16).padStart(2, '0'); }
      if (hex !== asset.digest) { throw new Error('安装包校验失败，请重试'); }
      await HapUpdateIdentity.verify(file.fd, asset.size, asset.version);
    } finally {
      await fs.close(file);
    }
  }

  static async open(context: common.UIAbilityContext, path: string): Promise<void> {
    const uri = fileUri.getUriFromPath(path);
    try {
      await context.startAbility({
        action: 'ohos.want.action.viewData',
        uri,
        type: 'application/octet-stream',
        flags: wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION
      });
    } catch (error) {
      if (!UpdateDownloader.noHandler((error as BusinessError).code)) { throw new Error('打开失败，请重试'); }
      // 也支持只声明了 HarmonyOS HAP 类型的接收应用。
      try {
        await context.startAbility({
          action: 'ohos.want.action.viewData',
          uri,
          type: 'openharmony.hap',
          flags: wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION
        });
      } catch (fallbackError) {
        throw new Error(UpdateDownloader.noHandler((fallbackError as BusinessError).code)
          ? '设备上没有可打开 HAP 的应用，请安装支持 HAP 的签名工具后重试'
          : '打开失败，请重试');
      }
    }
  }

  private static noHandler(errorCode: number): boolean {
    return errorCode === 16000019 || errorCode === 16000001;
  }

  static discard(path: string): void {
    try { fs.unlinkSync(path); } catch (error) { /* 文件可能已被清理 */ }
  }

  private static removeOldFiles(dir: string): void {
    const cutoff = Date.now() - RETENTION_MS;
    try {
      for (const name of fs.listFileSync(dir)) {
        if (RESUME_FILE.test(name)) {
          const modified = fs.statSync(`${dir}/${name}`).mtime;
          if ((modified < 1e12 ? modified * 1000 : modified) < cutoff) { UpdateDownloader.discard(`${dir}/${name}`); }
          continue;
        }
        const match = UPDATE_FILE.exec(name.endsWith('.part') ? name.slice(0, -5) : name);
        if (match !== null && Number(match[1]) < cutoff) { UpdateDownloader.discard(`${dir}/${name}`); }
      }
    } catch (error) { /* 旧文件清理不阻塞新下载 */ }
  }
}

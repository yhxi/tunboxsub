import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { HttpBodyCodec } from '../subscription/HttpBodyCodec';

const END_RECORD_SIZE = 22;
const ZIP_MAX_COMMENT = 65535;
const CENTRAL_HEADER_SIZE = 46;
const LOCAL_HEADER_SIZE = 30;
const MAX_DIRECTORY_BYTES = 2 * 1024 * 1024;
const MAX_MANIFEST_BYTES = 256 * 1024;
const MANIFEST_NAME = 'module.json';
const BUNDLE_NAME = 'com.yhxi.tunboxsub';

class ArchiveEntry {
  offset: number = 0;
  method: number = 0;
  packedSize: number = 0;
  size: number = 0;
}

interface HapAppIdentity {
  bundleName: string;
  versionName: string;
  versionCode: number;
}

interface HapManifest {
  app?: HapAppIdentity;
}

export class HapUpdateIdentity {
  static async verify(fd: number, size: number, expectedVersion: string): Promise<void> {
    let app: HapAppIdentity | undefined;
    try {
      const directory = await HapUpdateIdentity.readDirectory(fd, size);
      const entry = HapUpdateIdentity.findManifest(directory);
      const bytes = await HapUpdateIdentity.readManifest(fd, size, entry);
      app = (JSON.parse(util.TextDecoder.create('utf-8').decodeToString(bytes)) as HapManifest)?.app;
    } catch (_error) {
      throw new Error('无法读取 HAP 的应用身份');
    }
    if (app?.bundleName !== BUNDLE_NAME) {
      throw new Error('安装包不属于 TunboxSub');
    }
    if (app.versionName !== expectedVersion || !Number.isSafeInteger(app.versionCode) || app.versionCode <= 0) {
      throw new Error('安装包版本与发布版本不一致');
    }
  }

  private static async readDirectory(fd: number, fileSize: number): Promise<ArrayBuffer> {
    const tailLength = Math.min(fileSize, END_RECORD_SIZE + ZIP_MAX_COMMENT);
    const tail = new DataView(await HapUpdateIdentity.read(fd, fileSize - tailLength, tailLength));
    for (let i = tailLength - END_RECORD_SIZE; i >= 0; i--) {
      if (tail.getUint32(i, true) !== 0x06054b50 ||
        i + END_RECORD_SIZE + tail.getUint16(i + 20, true) !== tailLength) {
        continue;
      }
      const length = tail.getUint32(i + 12, true);
      const offset = tail.getUint32(i + 16, true);
      if (tail.getUint32(i + 4, true) !== 0 ||
        length < CENTRAL_HEADER_SIZE || length > MAX_DIRECTORY_BYTES ||
        offset + length !== fileSize - tailLength + i) {
        break;
      }
      return await HapUpdateIdentity.read(fd, offset, length);
    }
    throw new Error('Invalid HAP directory');
  }

  private static findManifest(buffer: ArrayBuffer): ArchiveEntry {
    const directory = new DataView(buffer);
    let manifest: ArchiveEntry | null = null;
    let cursor = 0;
    while (cursor + CENTRAL_HEADER_SIZE <= buffer.byteLength) {
      if (directory.getUint32(cursor, true) !== 0x02014b50) { break; }
      const nameLength = directory.getUint16(cursor + 28, true);
      const nameOffset = cursor + CENTRAL_HEADER_SIZE;
      const next = nameOffset + nameLength +
        directory.getUint16(cursor + 30, true) + directory.getUint16(cursor + 32, true);
      if (next > buffer.byteLength) { break; }
      if (nameLength === MANIFEST_NAME.length && util.TextDecoder.create('utf-8')
        .decodeToString(new Uint8Array(buffer, nameOffset, nameLength)) === MANIFEST_NAME) {
        if (manifest !== null || (directory.getUint16(cursor + 8, true) & 1) !== 0) {
          throw new Error('Ambiguous HAP manifest');
        }
        manifest = new ArchiveEntry();
        manifest.method = directory.getUint16(cursor + 10, true);
        manifest.packedSize = directory.getUint32(cursor + 20, true);
        manifest.size = directory.getUint32(cursor + 24, true);
        manifest.offset = directory.getUint32(cursor + 42, true);
      }
      cursor = next;
    }
    if (manifest === null || cursor !== buffer.byteLength || manifest.size === 0 ||
      manifest.size > MAX_MANIFEST_BYTES || manifest.packedSize === 0 || manifest.packedSize > MAX_MANIFEST_BYTES) {
      throw new Error('Invalid HAP manifest size');
    }
    return manifest;
  }

  private static async readManifest(fd: number, fileSize: number, entry: ArchiveEntry): Promise<Uint8Array> {
    if (entry.offset + LOCAL_HEADER_SIZE + MANIFEST_NAME.length > fileSize) {
      throw new Error('Invalid HAP manifest offset');
    }
    const header = await HapUpdateIdentity.read(fd, entry.offset, LOCAL_HEADER_SIZE + MANIFEST_NAME.length);
    const view = new DataView(header);
    const name = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(header, LOCAL_HEADER_SIZE));
    const offset = entry.offset + header.byteLength + view.getUint16(28, true);
    if (view.getUint32(0, true) !== 0x04034b50 || (view.getUint16(6, true) & 1) !== 0 ||
      view.getUint16(8, true) !== entry.method || view.getUint16(26, true) !== MANIFEST_NAME.length ||
      name !== MANIFEST_NAME || offset + entry.packedSize > fileSize || (entry.method !== 0 && entry.method !== 8)) {
      throw new Error('Invalid HAP manifest entry');
    }
    const packed = new Uint8Array(await HapUpdateIdentity.read(fd, offset, entry.packedSize));
    const content = entry.method === 8 ? HttpBodyCodec.inflateRaw(packed, entry.size) : packed;
    if (content.length !== entry.size) { throw new Error('Invalid HAP manifest content'); }
    return content;
  }

  private static async read(fd: number, offset: number, length: number): Promise<ArrayBuffer> {
    const buffer = new ArrayBuffer(length);
    if (await fs.read(fd, buffer, { offset }) !== length) { throw new Error('Truncated HAP'); }
    return buffer;
  }
}

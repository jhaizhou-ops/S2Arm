// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';

// Save archives use a small pure-ArkTS STORE ZIP codec. Keeping the reader in
// this module lets import validate every entry name before writing any bytes.
const ZIP_MAX_ARCHIVE_BYTES = 128 * 1024 * 1024;
const ZIP_MAX_TOTAL_BYTES = 512 * 1024 * 1024;
const ZIP_MAX_ENTRIES = 10000;
const CRC_TABLE: number[] = [];
for (let n = 0; n < 256; n++) {
  let c = n;
  for (let k = 0; k < 8; k++) c = (c & 1) !== 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
  CRC_TABLE.push(c >>> 0);
}

interface ZipEntry {
  name: string;
  directory: boolean;
  dataStart: number;
  size: number;
  crc: number;
}
interface SaveItem {
  path: string;
  name: string;
  directory: boolean;
  size: number;
}
interface SaveTotals {
  bytes: number;
  files: number;
}
interface BuiltEntry {
  name: string;
  crc: number;
  size: number;
  offset: number;
}

/** Reject absolute paths, drive prefixes, backslashes and dot segments in a ZIP entry. */
export function isSafeArchiveEntry(name: string): boolean {
  if (typeof name !== 'string' || name.length === 0 || name.length > 1024) return false;
  if (name.charAt(0) === '/' || name.indexOf('\\') >= 0 || name.indexOf(':') >= 0) return false;
  for (let i = 0; i < name.length; i++) if (name.charCodeAt(i) < 32) return false;
  let end = name.length;
  if (name.charAt(end - 1) === '/') end--;
  if (end === 0) return false;
  const parts: string[] = name.substring(0, end).split('/');
  for (const part of parts) {
    if (part.length === 0 || part === '.' || part === '..') return false;
  }
  return true;
}

function validSegment(value: string, label: string): void {
  if (value.length === 0 || value === '.' || value === '..' || value.indexOf('..') >= 0 ||
      value.indexOf('/') >= 0 || value.indexOf('\\') >= 0 || value.indexOf(':') >= 0) {
    throw new Error(label + '无效');
  }
}

function pathExists(path: string): boolean {
  try { return fs.accessSync(path); } catch (error) { return false; }
}
function isDirectory(path: string): boolean {
  try { return fs.accessSync(path) && fs.statSync(path).isDirectory(); } catch (error) { return false; }
}
function removeTree(path: string): void {
  if (!pathExists(path)) return;
  const stat = fs.lstatSync(path);
  if (stat.isSymbolicLink() || !stat.isDirectory()) { fs.unlinkSync(path); return; }
  for (const name of fs.listFileSync(path, { recursion: false, listNum: 0 })) removeTree(path + '/' + name);
  fs.rmdirSync(path);
}
function directoryBytes(path: string): number {
  let total = 0;
  for (const name of fs.listFileSync(path, { recursion: false, listNum: 0 })) {
    const child = path + '/' + name;
    const stat = fs.lstatSync(child);
    if (stat.isSymbolicLink()) continue;
    if (stat.isDirectory()) total += directoryBytes(child);
    else if (stat.isFile()) total += stat.size;
  }
  return total;
}

function saveRoot(titleDir: string): string | null {
  const bis = titleDir + '/bis/user/save';
  if (isDirectory(bis)) return bis;
  const save = titleDir + '/save';
  return isDirectory(save) ? save : null;
}

/** Total bytes in the active save tree; missing state, save directory or files count as zero. */
export function calcSaveSizeBytes(filesDir: string, titleId: string): number {
  try {
    validSegment(titleId, '标题 ID ');
    const root = saveRoot(filesDir + '/states/' + titleId);
    return root === null ? 0 : directoryBytes(root);
  } catch (error) { return 0; }
}

/** Remove only <files>/games/<key>. Save states are never in this path. */
export function deleteGameKeepSaves(filesDir: string, key: string): void {
  validSegment(key, '游戏键 ');
  const target = filesDir + '/games/' + key;
  if (pathExists(target)) removeTree(target);
}

function excluded(name: string): boolean {
  return name === 'direct-cache' || name.endsWith('.log') || name === 'graphics_mode' ||
    (name.startsWith('debug-') && name.endsWith('.txt'));
}
function collectSaveItems(root: string, prefix: string, items: SaveItem[], totals: SaveTotals): void {
  const names = fs.listFileSync(root, { recursion: false, listNum: 0 });
  names.sort();
  for (const name of names) {
    if (excluded(name)) continue;
    const child = root + '/' + name;
    const stat = fs.lstatSync(child);
    if (stat.isSymbolicLink()) continue;
    const archiveName = prefix.length === 0 ? name : prefix + '/' + name;
    if (stat.isDirectory()) {
      items.push({ path: child, name: archiveName + '/', directory: true, size: 0 });
      collectSaveItems(child, archiveName, items, totals);
    } else if (stat.isFile()) {
      totals.bytes += stat.size; totals.files++;
      items.push({ path: child, name: archiveName, directory: false, size: stat.size });
    }
  }
}

function readFileBytes(path: string, limit: number): Uint8Array {
  const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
  try {
    const stat = fs.statSync(file.fd);
    if (!stat.isFile() || stat.size < 0 || stat.size > limit) throw new Error('文件过大，无法处理');
    const out = new Uint8Array(stat.size);
    let done = 0;
    while (done < stat.size) {
      const part = new ArrayBuffer(Math.min(65536, stat.size - done));
      const count = fs.readSync(file.fd, part);
      if (count <= 0) throw new Error('文件读取不完整');
      out.set(new Uint8Array(part, 0, count), done); done += count;
    }
    return out;
  } finally { fs.closeSync(file); }
}
function writeBytes(path: string, data: Uint8Array, create: boolean): void {
  let flags = fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC;
  if (create) flags |= fs.OpenMode.CREATE;
  const file = fs.openSync(path, flags);
  try {
    let done = 0;
    while (done < data.length) {
      const chunk = data.slice(done, Math.min(data.length, done + 65536)).buffer as ArrayBuffer;
      const count = fs.writeSync(file.fd, chunk);
      if (count <= 0) throw new Error('文件写入不完整');
      done += count;
    }
    fs.fsyncSync(file.fd);
  } finally { fs.closeSync(file); }
}
function utf8(text: string): Uint8Array { return util.TextEncoder.create('utf-8').encodeInto(text); }
function decodeUtf8(bytes: Uint8Array): string {
  try { return util.TextDecoder.create('utf-8', { fatal: true, ignoreBOM: true }).decodeToString(bytes); }
  catch (error) { throw new Error('ZIP 条目名不是有效的 UTF-8'); }
}
function crc32(data: Uint8Array, start: number, length: number): number {
  let crc = 0xFFFFFFFF;
  for (let i = start; i < start + length; i++) crc = (crc >>> 8) ^ CRC_TABLE[(crc ^ data[i]) & 0xFF];
  return (crc ^ 0xFFFFFFFF) >>> 0;
}
function concatBytes(chunks: Uint8Array[]): Uint8Array {
  let total = 0; for (const chunk of chunks) total += chunk.length;
  const out = new Uint8Array(total); let at = 0;
  for (const chunk of chunks) { out.set(chunk, at); at += chunk.length; }
  return out;
}
function dosStamp(now: Date): number[] {
  const year = Math.max(1980, now.getFullYear());
  return [(now.getHours() << 11) | (now.getMinutes() << 5) | (now.getSeconds() >> 1),
    ((year - 1980) << 9) | ((now.getMonth() + 1) << 5) | now.getDate()];
}

function buildZip(items: SaveItem[]): Uint8Array {
  if (items.length === 0 || items.length > ZIP_MAX_ENTRIES) throw new Error('存档条目数量无效');
  const stamp = dosStamp(new Date());
  const localChunks: Uint8Array[] = [];
  const built: BuiltEntry[] = [];
  let offset = 0; let total = 0;
  for (const item of items) {
    const data = item.directory ? new Uint8Array(0) : readFileBytes(item.path, ZIP_MAX_ARCHIVE_BYTES);
    total += data.length;
    if (total > ZIP_MAX_TOTAL_BYTES || data.length > 0xFFFFFFFF) throw new Error('存档过大，无法导出');
    const name = utf8(item.name);
    if (name.length > 65535 || !isSafeArchiveEntry(item.name)) throw new Error('存档条目名无效');
    const crc = crc32(data, 0, data.length);
    const local = new Uint8Array(30 + name.length);
    const dv = new DataView(local.buffer);
    dv.setUint32(0, 0x04034B50, true); dv.setUint16(4, 20, true); dv.setUint16(6, 0x0800, true);
    dv.setUint16(8, 0, true); dv.setUint16(10, stamp[0], true); dv.setUint16(12, stamp[1], true);
    dv.setUint32(14, crc, true); dv.setUint32(18, data.length, true); dv.setUint32(22, data.length, true);
    dv.setUint16(26, name.length, true); dv.setUint16(28, 0, true); local.set(name, 30);
    localChunks.push(local); localChunks.push(data);
    built.push({ name: item.name, crc: crc, size: data.length, offset: offset });
    offset += local.length + data.length;
    if (offset > 0xFFFFFFFF) throw new Error('存档过大，无法导出');
  }
  const centralChunks: Uint8Array[] = []; let centralSize = 0;
  for (const entry of built) {
    const name = utf8(entry.name);
    const header = new Uint8Array(46 + name.length);
    const dv = new DataView(header.buffer);
    dv.setUint32(0, 0x02014B50, true); dv.setUint16(4, 20, true); dv.setUint16(6, 20, true);
    dv.setUint16(8, 0x0800, true); dv.setUint16(10, 0, true); dv.setUint16(12, stamp[0], true);
    dv.setUint16(14, stamp[1], true); dv.setUint32(16, entry.crc, true);
    dv.setUint32(20, entry.size, true); dv.setUint32(24, entry.size, true);
    dv.setUint16(28, name.length, true); dv.setUint32(42, entry.offset, true); header.set(name, 46);
    centralChunks.push(header); centralSize += header.length;
  }
  const end = new Uint8Array(22); const dv = new DataView(end.buffer);
  dv.setUint32(0, 0x06054B50, true); dv.setUint16(8, built.length, true);
  dv.setUint16(10, built.length, true); dv.setUint32(12, centralSize, true);
  dv.setUint32(16, offset, true);
  return concatBytes(localChunks.concat(centralChunks).concat([end]));
}

function parseZip(data: Uint8Array): ZipEntry[] {
  if (data.length < 22) throw new Error('不是有效的 ZIP 存档');
  const dv = new DataView(data.buffer, data.byteOffset, data.byteLength);
  let end = -1;
  const first = Math.max(0, data.length - 22 - 65535);
  for (let at = data.length - 22; at >= first; at--) {
    if (dv.getUint32(at, true) === 0x06054B50 && at + 22 + dv.getUint16(at + 20, true) === data.length) { end = at; break; }
  }
  if (end < 0) throw new Error('不是有效的 ZIP 存档');
  if (dv.getUint16(end + 4, true) !== 0 || dv.getUint16(end + 6, true) !== 0) throw new Error('不支持分卷 ZIP');
  const count = dv.getUint16(end + 10, true);
  if (count === 0 || count > ZIP_MAX_ENTRIES || count !== dv.getUint16(end + 8, true)) throw new Error('ZIP 条目数量无效');
  const centralSize = dv.getUint32(end + 12, true); const start = dv.getUint32(end + 16, true);
  if (start + centralSize > end) throw new Error('ZIP 中央目录越界');
  const entries: ZipEntry[] = []; const names: string[] = [];
  let at = start; let total = 0;
  for (let n = 0; n < count; n++) {
    if (at + 46 > start + centralSize || dv.getUint32(at, true) !== 0x02014B50) throw new Error('ZIP 中央目录损坏');
    const flags = dv.getUint16(at + 8, true);
    const method = dv.getUint16(at + 10, true);
    if ((flags & ~0x0800) !== 0 || method !== 0) throw new Error('仅支持本应用导出的未加密 STORE ZIP');
    const crc = dv.getUint32(at + 16, true); const packed = dv.getUint32(at + 20, true);
    const size = dv.getUint32(at + 24, true); const nameLen = dv.getUint16(at + 28, true);
    const extraLen = dv.getUint16(at + 30, true); const commentLen = dv.getUint16(at + 32, true);
    if (nameLen === 0 || packed !== size || size > ZIP_MAX_ARCHIVE_BYTES) throw new Error('ZIP 条目大小无效');
    total += size; if (total > ZIP_MAX_TOTAL_BYTES) throw new Error('解压后的存档过大');
    if (at + 46 + nameLen + extraLen + commentLen > start + centralSize) throw new Error('ZIP 中央目录条目越界');
    const nameBytes = data.subarray(at + 46, at + 46 + nameLen); const name = decodeUtf8(nameBytes);
    if (!isSafeArchiveEntry(name)) throw new Error('拦截不安全的 ZIP 条目路径：' + name);
    if (names.indexOf(name) >= 0) throw new Error('ZIP 含有重复条目：' + name);
    const directory = name.endsWith('/'); if (directory && (size !== 0 || crc !== 0)) throw new Error('ZIP 目录条目无效');
    const localOffset = dv.getUint32(at + 42, true);
    if (localOffset + 30 > start || dv.getUint32(localOffset, true) !== 0x04034B50) throw new Error('ZIP 本地条目损坏');
    if (dv.getUint16(localOffset + 6, true) !== flags || dv.getUint16(localOffset + 8, true) !== method) throw new Error('ZIP 条目标志不一致');
    const localNameLen = dv.getUint16(localOffset + 26, true); const localExtraLen = dv.getUint16(localOffset + 28, true);
    const dataStart = localOffset + 30 + localNameLen + localExtraLen;
    if (dataStart + size > start) throw new Error('ZIP 条目数据越界');
    if (localNameLen !== nameLen) throw new Error('ZIP 本地条目名长度不一致');
    const localName = decodeUtf8(data.subarray(localOffset + 30, localOffset + 30 + localNameLen));
    if (localName !== name) throw new Error('ZIP 本地条目名不一致');
    entries.push({ name: name, directory: directory, dataStart: dataStart, size: size, crc: crc });
    names.push(name); at += 46 + nameLen + extraLen + commentLen;
  }
  if (at !== start + centralSize) throw new Error('ZIP 中央目录长度不一致');
  return entries;
}

function writeStaged(data: Uint8Array, entries: ZipEntry[], staging: string): SaveTotals {
  fs.mkdirSync(staging, true);
  const totals: SaveTotals = { bytes: 0, files: 0 };
  for (const entry of entries) {
    const target = staging + '/' + entry.name;
    if (entry.directory) { if (!pathExists(target)) fs.mkdirSync(target, true); continue; }
    if (crc32(data, entry.dataStart, entry.size) !== entry.crc) throw new Error('ZIP 条目 CRC 校验失败：' + entry.name);
    const slash = entry.name.lastIndexOf('/');
    if (slash >= 0) { const parent = staging + '/' + entry.name.substring(0, slash); if (!pathExists(parent)) fs.mkdirSync(parent, true); }
    writeBytes(target, data.slice(entry.dataStart, entry.dataStart + entry.size), true);
    totals.bytes += entry.size; totals.files++;
  }
  if (totals.files === 0 || totals.bytes === 0) throw new Error('存档为空');
  return totals;
}

function dateStamp(): string {
  const d = new Date();
  const m = d.getMonth() + 1; const day = d.getDate();
  return d.getFullYear().toString() + (m < 10 ? '0' : '') + m.toString() + (day < 10 ? '0' : '') + day.toString();
}
function uniqueChild(parent: string, prefix: string): string {
  const base = parent + '/' + prefix + Date.now().toString();
  let path = base; let n = 1;
  while (pathExists(path)) { n++; path = base + '-' + n.toString(); }
  return path;
}

/** Export the active save tree through the document picker; temporary files are always removed. */
export async function exportGameSave(ctx: common.UIAbilityContext, filesDir: string, key: string, titleId: string): Promise<string> {
  validSegment(key, '游戏键 '); validSegment(titleId, '标题 ID ');
  const titleDir = filesDir + '/states/' + titleId;
  const root = saveRoot(titleDir);
  if (root === null) throw new Error('暂无存档');
  const items: SaveItem[] = []; const totals: SaveTotals = { bytes: 0, files: 0 };
  collectSaveItems(root, '', items, totals);
  if (totals.files === 0 || totals.bytes === 0) throw new Error('暂无存档');
  if (totals.bytes > ZIP_MAX_TOTAL_BYTES) throw new Error('存档过大，无法导出');
  const archive = buildZip(items);
  const fileName = 'S2Arm-save-' + key + '-' + dateStamp() + '.zip';
  const temp = uniqueChild(filesDir, 'save-export-') + '.zip';
  try {
    writeBytes(temp, archive, true);
    const view = new picker.DocumentViewPicker(ctx);
    const uris = await view.save({ newFileNames: [fileName], fileSuffixChoices: ['ZIP 存档|.zip'] });
    if (uris.length === 0) return '已取消导出';
    writeBytes(uris[0], archive, false);
    return '存档已导出：' + fileName;
  } finally {
    try { if (pathExists(temp)) fs.unlinkSync(temp); } catch (error) { }
  }
}

/** Validate a picked ZIP, extract to staging, then swap it in with a timestamped backup. */
export async function importGameSave(ctx: common.UIAbilityContext, filesDir: string, key: string, titleId: string): Promise<string> {
  validSegment(key, '游戏键 '); validSegment(titleId, '标题 ID ');
  const view = new picker.DocumentViewPicker(ctx);
  const uris = await view.select({ maxSelectNumber: 1, fileSuffixFilters: ['ZIP 存档|.zip'] });
  if (uris.length === 0) return '已取消导入';
  const data = readFileBytes(uris[0], ZIP_MAX_ARCHIVE_BYTES);
  const entries = parseZip(data);
  const titleDir = filesDir + '/states/' + titleId;
  if (!pathExists(titleDir)) fs.mkdirSync(titleDir, true);
  const bis = titleDir + '/bis/user/save'; const legacy = titleDir + '/save';
  let target = legacy;
  if (isDirectory(bis)) target = bis; else if (isDirectory(legacy)) target = legacy;
  const staging = uniqueChild(titleDir, 'save-staging-');
  let moved = false; let backup = '';
  try {
    writeStaged(data, entries, staging);
    if (pathExists(target)) {
      backup = uniqueChild(titleDir, 'save-backup-');
      fs.renameSync(target, backup); moved = true;
    }
    fs.renameSync(staging, target);
    if (moved) return '存档已导入，原存档已备份为 ' + backup.substring(backup.lastIndexOf('/') + 1);
    return '存档已导入';
  } catch (error) {
    if (moved && !pathExists(target) && pathExists(backup)) {
      try { fs.renameSync(backup, target); } catch (rollbackError) { }
    }
    throw error as Error;
  } finally {
    try { if (pathExists(staging)) removeTree(staging); } catch (cleanupError) { }
  }
}

import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ensureTermAssets } from './TermAssets';
import { execShell, quoteArg, runTarExtract } from './ShellExec';

const TAG: string = 'ORStudio';
const RAW_PREFIX: string = 'orfs';

let progressListener: (msg: string) => void = (msg: string) => {};
let preparing: Promise<boolean> | undefined = undefined;
let runtimeReadyRoot: string = '';
let versionCache: string = '';

export function setOrfsProgressListener(cb: (msg: string) => void): void {
  progressListener = cb;
}

function progress(msg: string): void {
  hilog.info(0x0000, TAG, 'orfs %{public}s', msg);
  progressListener(msg);
}

function context(): common.UIAbilityContext | undefined {
  return AppStorage.get<common.UIAbilityContext>('abilityContext');
}

export function filesRoot(): string {
  const ctx: common.UIAbilityContext | undefined = context();
  return ctx === undefined ? '' : ctx.filesDir;
}

export function orfsRuntimeRoot(): string {
  const root: string = filesRoot();
  return root.length > 0 ? root + '/orfs-runtime' : '';
}

export function orfsPdkRoot(): string {
  const root: string = filesRoot();
  return root.length > 0 ? root + '/orfs-pdk' : '';
}

export function orfsExampleRoot(): string {
  const root: string = filesRoot();
  return root.length > 0 ? root + '/orfs-examples' : '';
}

export function orfsHelpRoot(): string {
  const root: string = filesRoot();
  return root.length > 0 ? root + '/orfs-help' : '';
}

export function orfsVersion(): string {
  if (versionCache.length > 0) {
    return versionCache;
  }
  const ctx: common.UIAbilityContext | undefined = context();
  if (ctx === undefined) {
    return '';
  }
  try {
    const raw: Uint8Array = ctx.resourceManager.getRawFileContentSync('orfs/version.txt');
    let s: string = '';
    for (let i: number = 0; i < raw.byteLength; i++) {
      s += String.fromCharCode(raw[i]);
    }
    versionCache = s.trim();
  } catch (e) {
    versionCache = '';
  }
  return versionCache;
}

function readSmall(path: string): string {
  try {
    const st: fileIo.Stat = fileIo.statSync(path);
    const size: number = Number(st.size);
    if (size <= 0 || size > 65536) {
      return '';
    }
    const f: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
      const buf: ArrayBuffer = new ArrayBuffer(size);
      fileIo.readSync(f.fd, buf, { offset: 0, length: size });
      let s: string = '';
      const u8: Uint8Array = new Uint8Array(buf);
      for (let i: number = 0; i < u8.byteLength; i++) {
        s += String.fromCharCode(u8[i]);
      }
      return s;
    } finally {
      fileIo.closeSync(f);
    }
  } catch (e) {
    return '';
  }
}

function writeSmall(path: string, text: string, mode?: number): void {
  const slash: number = path.lastIndexOf('/');
  if (slash > 0) {
    const dir: string = path.substring(0, slash);
    try {
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir, true);
      }
    } catch (e) {
      // ignore
    }
  }
  const f: fileIo.File = fileIo.openSync(path,
    fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
  try {
    if (text.length > 0) {
      const bytes: Uint8Array = new Uint8Array(text.length);
      for (let i: number = 0; i < text.length; i++) {
        bytes[i] = text.charCodeAt(i) & 0xff;
      }
      const ab: ArrayBuffer = new ArrayBuffer(bytes.byteLength);
      new Uint8Array(ab).set(bytes);
      fileIo.writeSync(f.fd, ab);
    }
  } finally {
    fileIo.closeSync(f);
  }
}

function chunkCountOf(name: string): number {
  const ctx: common.UIAbilityContext | undefined = context();
  if (ctx === undefined) {
    return 0;
  }
  try {
    const raw: Uint8Array = ctx.resourceManager.getRawFileContentSync('orfs/manifest.txt');
    let s: string = '';
    for (let i: number = 0; i < raw.byteLength; i++) {
      s += String.fromCharCode(raw[i]);
    }
    for (const line of s.split('\n')) {
      const parts: string[] = line.split('|');
      if (parts.length >= 3 && parts[0] === name) {
        return Number.parseInt(parts[2], 10);
      }
    }
  } catch (e) {
    // fall through
  }
  return 0;
}

function pad3(n: number): string {
  if (n < 10) {
    return '00' + n.toString();
  }
  if (n < 100) {
    return '0' + n.toString();
  }
  return n.toString();
}

function copyChunks(name: string, target: string): number {
  const ctx: common.UIAbilityContext | undefined = context();
  if (ctx === undefined) {
    return -1;
  }
  const count: number = chunkCountOf(name);
  if (count <= 0) {
    return -1;
  }
  const slash: number = target.lastIndexOf('/');
  if (slash > 0) {
    const dir: string = target.substring(0, slash);
    if (!fileIo.accessSync(dir)) {
      fileIo.mkdirSync(dir, true);
    }
  }
  let f: fileIo.File | undefined = undefined;
  try {
    if (fileIo.accessSync(target)) {
      fileIo.unlinkSync(target);
    }
    f = fileIo.openSync(target, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE);
    let offset: number = 0;
    for (let i: number = 0; i < count; i++) {
      const chunkName: string = 'orfs/' + name + '/' + pad3(i) + '.chunk';
      const raw: Uint8Array = ctx.resourceManager.getRawFileContentSync(chunkName);
      if (raw.byteLength === 0) {
        continue;
      }
      const ab: ArrayBuffer = new ArrayBuffer(raw.byteLength);
      new Uint8Array(ab).set(raw);
      fileIo.writeSync(f.fd, ab, { offset: offset });
      offset += raw.byteLength;
    }
    return offset;
  } catch (e) {
    hilog.error(0x0000, TAG, 'copy chunks %{public}s failed', name);
    return -1;
  } finally {
    if (f !== undefined) {
      try {
        fileIo.closeSync(f);
      } catch (e) {
        // ignore
      }
    }
  }
}

function readyOf(name: string): boolean {
  const root: string = filesRoot();
  if (root.length === 0) {
    return false;
  }
  const ver: string = orfsVersion();
  const marker: string = root + '/orfs-' + name + '.ready';
  if (ver.length === 0) {
    return false;
  }
  return readSmall(marker).trim() === ver;
}

function markReady(name: string): void {
  const root: string = filesRoot();
  if (root.length > 0) {
    writeSmall(root + '/orfs-' + name + '.ready', orfsVersion() + '\n');
  }
}

async function extractComponent(name: string, destRoot: string): Promise<boolean> {
  if (readyOf(name)) {
    return true;
  }
  const root: string = filesRoot();
  if (root.length === 0) {
    return false;
  }
  const ver: string = orfsVersion();
  if (ver.length === 0) {
    hilog.error(0x0000, TAG, 'orfs version missing from rawfile');
    return false;
  }
  progress('Extracting ' + name + '...');
  const archive: string = root + '/orfs-cache-' + name + '.tar.gz';
  const copied: number = copyChunks(name, archive);
  if (copied <= 0) {
    progress('Missing packaged asset: ' + name);
    return false;
  }
  if (!fileIo.accessSync(destRoot)) {
    fileIo.mkdirSync(destRoot, true);
  }
  const code: number = await runTarExtract(archive, destRoot);
  try {
    fileIo.unlinkSync(archive);
  } catch (e) {
    // ignore
  }
  if (code !== 0) {
    progress('Extract failed: ' + name + ' (code ' + code.toString() + ')');
    return false;
  }
  if (name === 'runtime') {
    const rt: string = destRoot;
    const bashLine: string = "'1s|^#!/usr/bin/env bash|#!" + rt + "/bin/bash|'";
    const pyLine: string = "'1s|^#!/usr/bin/env python3|#!" + rt + "/bin/python3|'";
    const patch: string = "/bin/chmod 755 " + quoteArg(rt + '/bin') + "/*"
      + " && /bin/sed -i " + bashLine + " " + quoteArg(rt + '/flow/scripts/synth.sh')
      + " && /bin/sed -i " + bashLine + " " + quoteArg(rt + '/flow/scripts/flow.sh')
      + " && /bin/sed -i " + pyLine + " " + quoteArg(rt + '/flow/scripts/defaults.py')
      + " && /bin/sed -i " + pyLine + " " + quoteArg(rt + '/flow/scripts/run_command.py')
      + " && echo PATCHED";
    progress('Preparing runtime environment...');
    try {
      const pc: number = await execShell(patch, rt, 120000);
      if (pc !== 0) {
        hilog.warn(0x0000, TAG, 'runtime shebang patch code=%{public}d', pc);
      }
    } catch (e) {
      hilog.warn(0x0000, TAG, 'runtime shebang patch failed');
    }
  }
  markReady(name);
  progress(name + ' ready');
  return true;
}

function cleanupRuntimeShims(rt: string): void {
  const bin: string = rt + '/bin';
  const list: string = readSmall(bin + '/toybox.applets');
  const names: string[] = list.length > 0 ? list.split('\n') : [];
  for (const raw of names) {
    const name: string = raw.trim();
    if (name.length === 0) {
      continue;
    }
    try {
      const link: string = bin + '/' + name;
      if (fileIo.accessSync(link)) {
        fileIo.unlinkSync(link);
      }
    } catch (e) {
      // best effort
    }
  }
  for (const fixed of ['toybox', 'sh', 'toybox.applets']) {
    try {
      const path: string = bin + '/' + fixed;
      if (fileIo.accessSync(path)) {
        fileIo.unlinkSync(path);
      }
    } catch (e) {
      // best effort
    }
  }
  // These system libraries shadow the /system/lib64 copies used by
  // /system/bin toybox applets and must not be in the app's LD_LIBRARY_PATH.
  const libDir: string = rt + '/lib';
  for (const lib of ['libcrypto_openssl.z.so', 'libssl_openssl.z.so',
                     'libselinux.z.so', 'libpcre2.z.so']) {
    try {
      const path: string = libDir + '/' + lib;
      if (fileIo.accessSync(path)) {
        fileIo.unlinkSync(path);
      }
    } catch (e) {
      // best effort
    }
  }
}

export async function ensureRuntime(): Promise<boolean> {
  const root: string = filesRoot();
  if (root.length === 0) {
    return false;
  }
  const rt: string = orfsRuntimeRoot();
  if (readyOf('runtime') && runtimeReadyRoot === rt) {
    cleanupRuntimeShims(rt);
    return true;
  }
  if (preparing !== undefined) {
    return preparing;
  }
  preparing = new Promise<boolean>((resolve: (v: boolean) => void) => {
    setTimeout(() => {
      (async () => {
        try {
          await ensureTermAssets();
          const ok: boolean = await extractComponent('runtime', rt);
          if (ok) {
            try {
              cleanupRuntimeShims(rt);
            } catch (e) {
              hilog.warn(0x0000, TAG, 'runtime applet cleanup failed');
            }
            runtimeReadyRoot = rt;
          }
          resolve(ok);
        } catch (e) {
          hilog.error(0x0000, TAG, 'ensureRuntime failed');
          resolve(false);
        } finally {
          preparing = undefined;
        }
      })();
    }, 0);
  });
  return preparing;
}

export async function ensurePdks(): Promise<boolean> {
  const root: string = filesRoot();
  if (root.length === 0) {
    return false;
  }
  return extractComponent('pdks', root + '/orfs-pdk');
}

export function ensureExampleMakefile(projectRoot: string): void {
  if (projectRoot.length === 0 || fileIo.accessSync(projectRoot + '/Makefile')) {
    return;
  }
  const ctx: common.UIAbilityContext | undefined = context();
  if (ctx === undefined) {
    return;
  }
  try {
    const raw: Uint8Array = ctx.resourceManager.getRawFileContentSync('orfs/example-Makefile.mk');
    let text: string = '';
    for (let i: number = 0; i < raw.byteLength; i++) {
      text += String.fromCharCode(raw[i]);
    }
    writeSmall(projectRoot + '/Makefile', text);
  } catch (e) {
    hilog.warn(0x0000, TAG, 'example Makefile write failed');
  }
}

export async function ensureExample(): Promise<boolean> {
  const root: string = filesRoot();
  if (root.length === 0) {
    return false;
  }
  const exRoot: string = root + '/orfs-examples';
  const marker: string = root + '/orfs-example.ready';
  if (readyOf('example') && (!fileIo.accessSync(exRoot + '/sky130hd-gcd/Makefile')
      || !fileIo.accessSync(exRoot + '/sky130hd-ibex/Makefile'))) {
    try {
      fileIo.unlinkSync(marker);
    } catch (e) {
      // A missing marker means the component is extracted again below.
    }
  }
  const ok: boolean = await extractComponent('example', exRoot);
  if (ok) {
    ensureExampleMakefile(exRoot + '/sky130hd-gcd');
    ensureExampleMakefile(exRoot + '/sky130hd-ibex');
  }
  return ok;
}

export async function ensureHelp(): Promise<boolean> {
  const root: string = filesRoot();
  if (root.length === 0) {
    return false;
  }
  return extractComponent('help', root + '/orfs-help');
}

export async function ensureAll(): Promise<boolean> {
  const okRt: boolean = await ensureRuntime();
  if (!okRt) {
    return false;
  }
  const okPdks: boolean = await ensurePdks();
  if (!okPdks) {
    return false;
  }
  return await ensureExample();
}

export function runtimeBin(name: string): string {
  return orfsRuntimeRoot() + '/bin/' + name;
}

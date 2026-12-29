import { common } from '@kit.AbilityKit';
import { fileIo, fileShare, fileUri, picker } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { EntryKind } from './HostProtocol';

const MAX_NAME: number = 512;

// One directory entry of the local workbench.
export class LocalEntry {
  name: string = '';
  kind: number = EntryKind.FILE;
  size: number = 0;
  mtime: number = 0;
}

export class LocalRead {
  data: Uint8Array = new Uint8Array(0);
  truncated: boolean = false;
  mtime: number = 0;
}

// Local file errors carry an errno-like code so the editor can tell "changed
// on disk" (-17) from everything else, like the old host daemon did.
export class LocalError extends Error {
  code: number = 0;

  constructor(code: number, message: string) {
    super(message);
    this.code = code;
  }
}

function context(): common.UIAbilityContext | undefined {
  return AppStorage.get<common.UIAbilityContext>('abilityContext');
}

function errorText(e: Object): string {
  const err: BusinessError = e as BusinessError;
  const msg: string | undefined = err.message;
  if (msg !== undefined && msg.length > 0) {
    return msg;
  }
  const s: string = e.toString();
  return s.length > 0 ? s : 'file operation failed';
}

export function localErrorText(e: Object): string {
  return errorText(e);
}

function fail(e: Object, fallback: string): LocalError {
  const be: BusinessError = e as BusinessError;
  const code: number = be.code === undefined ? -1 : be.code;
  const text: string = errorText(e);
  return new LocalError(code, text.length > 0 ? text : fallback);
}

// The sandbox workspace shown when the app starts: writable without any
// permission, and the tree can be browsed like a project directory.
export function workspaceDir(): string {
  const ctx: common.UIAbilityContext | undefined = context();
  if (ctx === undefined) {
    return '/data/storage/el2/base/files/workspace';
  }
  const dir: string = ctx.filesDir + '/workspace';
  try {
    if (!fileIo.accessSync(dir)) {
      fileIo.mkdirSync(dir, true);
    }
    const welcome: string = dir + '/welcome.txt';
    if (!fileIo.accessSync(welcome)) {
      const text: string =
        'OpenROAD Studio local workspace\n\n'
        + 'This folder lives inside the app sandbox, so it works without any\n'
        + 'background service.\n\n'
        + 'Use "Open file..." to edit a file from the device, or "Open folder..."\n'
        + 'to browse a directory you pick.\n';
      const f: fileIo.File = fileIo.openSync(welcome,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      fileIo.writeSync(f.fd, text);
      fileIo.closeSync(f.fd);
    }
  } catch (e) {
    // A missing workspace is reported by the tree; nothing else to do here.
  }
  return dir;
}

// Home and working directory for the in-app shell: real paths, because a
// shell cannot use picker URIs.
export function sandboxHome(): string {
  const ctx: common.UIAbilityContext | undefined = context();
  return ctx === undefined ? '/data/storage/el2/base/files' : ctx.filesDir;
}

export function localPathOf(path: string): string {
  return realPath(path);
}

export function exists(path: string): boolean {
  if (path.length === 0) {
    return false;
  }
  if (path.indexOf('://') >= 0) {
    // statSync and accessSync both accept a picker URI even when its policy
    // is not active; actually opening it is the honest test.
    let file: fileIo.File | undefined = undefined;
    try {
      file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      return true;
    } catch (e) {
      return false;
    } finally {
      if (file !== undefined) {
        try {
          fileIo.closeSync(file);
        } catch (e) {
          // Already closed.
        }
      }
    }
  }
  try {
    return fileIo.accessSync(path);
  } catch (e) {
    return false;
  }
}

// Cheap sanity check for a remembered root: a picker grant does not survive a
// restart on every device, and a root that cannot be listed would greet the
// user with an error instead of the workspace.
export function canList(path: string): boolean {
  if (path.length === 0) {
    return false;
  }
  try {
    fileIo.listFileSync(realPath(path));
    return true;
  } catch (e) {
    return false;
  }
}

// fileIo can open a picker URI, but listFileSync needs the real path.  A
// picker grant makes that path usable for this app for the session.
function realPath(path: string): string {
  if (path.indexOf('://') < 0) {
    return path;
  }
  try {
    return new fileUri.FileUri(path).path;
  } catch (e) {
    return path;
  }
}

export function joinPath(dir: string, name: string): string {
  if (dir.length === 0) {
    return name;
  }
  if (dir.endsWith('/')) {
    return dir + name;
  }
  return dir + '/' + name;
}

export function parentOf(path: string): string {
  const scheme: number = path.indexOf('://');
  const floor: number = scheme >= 0 ? scheme + 3 : 0;
  const slash: number = path.lastIndexOf('/');
  if (slash <= floor) {
    return path.substring(0, slash + 1);
  }
  return path.substring(0, slash);
}

export function baseName(path: string): string {
  const slash: number = path.lastIndexOf('/');
  const name: string = slash >= 0 ? path.substring(slash + 1) : path;
  try {
    return decodeURIComponent(name);
  } catch (e) {
    return name;
  }
}

// Directory (1), file (0), or -1 when the path cannot be inspected.
export function pathKind(path: string): number {
  if (path.length === 0) {
    return -1;
  }
  try {
    const st: fileIo.Stat = fileIo.statSync(realPath(path));
    return st.isDirectory() ? EntryKind.DIR : EntryKind.FILE;
  } catch (e) {
    return -1;
  }
}

export function makeDir(path: string): void {
  const real: string = realPath(path);
  try {
    if (!fileIo.accessSync(real)) {
      fileIo.mkdirSync(real, true);
    }
  } catch (e) {
    try {
      if (fileIo.accessSync(real)) {
        return;
      }
    } catch (e2) {
      // fall through to the original error
    }
    throw fail(e, 'cannot create this directory');
  }
}

export function createEmpty(path: string): void {
  let file: fileIo.File | undefined = undefined;
  try {
    file = fileIo.openSync(realPath(path),
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
  } catch (e) {
    throw fail(e, 'cannot create this file');
  } finally {
    if (file !== undefined) {
      try {
        fileIo.closeSync(file);
      } catch (e) {
        // Already closed.
      }
    }
  }
}

export function removePath(path: string, dir: boolean): void {
  try {
    const real: string = realPath(path);
    if (dir) {
      let entries: LocalEntry[] = [];
      try {
        entries = listDir(real);
      } catch (e) {
        entries = [];
      }
      for (const e of entries) {
        removePath(joinPath(real, e.name), e.kind === EntryKind.DIR);
      }
      fileIo.rmdirSync(real);
    } else {
      fileIo.unlinkSync(real);
    }
  } catch (e) {
    throw fail(e, 'cannot remove this path');
  }
}

export function renamePath(path: string, newPath: string): void {
  try {
    fileIo.renameSync(realPath(path), realPath(newPath));
  } catch (e) {
    throw fail(e, 'cannot rename this path');
  }
}

export function copyPath(src: string, dst: string): void {
  const kind: number = pathKind(src);
  if (kind < 0) {
    throw new LocalError(-2, 'no such file or directory');
  }
  try {
    if (kind === EntryKind.DIR) {
      makeDir(dst);
      for (const e of listDir(src)) {
        copyPath(joinPath(src, e.name), joinPath(dst, e.name));
      }
    } else {
      fileIo.copyFileSync(realPath(src), realPath(dst));
    }
  } catch (e) {
    throw fail(e, 'cannot copy this path');
  }
}

export function listDir(path: string): LocalEntry[] {
  const out: LocalEntry[] = [];
  if (path.length === 0) {
    throw new LocalError(-2, 'no such directory');
  }
  // A directory URI from the picker opens fine, but only its real path can be
  // enumerated; the grant covers that path too.
  const dirPath: string = realPath(path);
  let names: string[] = [];
  try {
    names = fileIo.listFileSync(dirPath);
  } catch (e) {
    throw fail(e, 'cannot list this directory');
  }
  for (const name of names) {
    if (name.length === 0 || name.length > MAX_NAME) {
      continue;
    }
    const full: string = joinPath(dirPath, name);
    const entry: LocalEntry = new LocalEntry();
    entry.name = name;
    try {
      const st: fileIo.Stat = fileIo.statSync(full);
      entry.kind = st.isDirectory() ? EntryKind.DIR : EntryKind.FILE;
      entry.size = st.size;
      entry.mtime = st.mtime * 1000;
    } catch (e) {
      // Vanished between list and stat: skip it rather than failing the list.
      continue;
    }
    out.push(entry);
  }
  out.sort((a: LocalEntry, b: LocalEntry) => {
    if (a.kind !== b.kind) {
      return a.kind === EntryKind.DIR ? -1 : 1;
    }
    return a.name.localeCompare(b.name);
  });
  return out;
}

export function readFile(path: string, maxBytes: number): LocalRead {
  const result: LocalRead = new LocalRead();
  let file: fileIo.File | undefined = undefined;
  try {
    const st: fileIo.Stat = fileIo.statSync(path);
    result.mtime = st.mtime * 1000;
    file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    const fst: fileIo.Stat = fileIo.statSync(file.fd);
    const size: number = Number(fst.size);
    const want: number = Math.max(0, Math.min(size, maxBytes));
    result.truncated = size > want;
    const buf: ArrayBuffer = new ArrayBuffer(want);
    let read: number = 0;
    while (read < want) {
      const n: number = fileIo.readSync(file.fd, buf, {
        offset: read,
        length: want - read
      });
      if (n <= 0) {
        break;
      }
      read += n;
    }
    result.data = new Uint8Array(buf.slice(0, read));
  } catch (e) {
    throw fail(e, 'cannot open this file');
  } finally {
    if (file !== undefined) {
      try {
        fileIo.closeSync(file);
      } catch (e) {
        // Already closed.
      }
    }
  }
  return result;
}

function mtimeOf(path: string): number {
  try {
    return fileIo.statSync(path).mtime * 1000;
  } catch (e) {
    return 0;
  }
}

export function writeFile(path: string, ifMtime: number, data: Uint8Array): number {
  const current: number = mtimeOf(path);
  if (ifMtime > 0 && current > 0 && current !== ifMtime) {
    throw new LocalError(-17, 'file changed on disk');
  }
  const buf: ArrayBuffer = new ArrayBuffer(data.byteLength);
  new Uint8Array(buf).set(data);
  const uri: boolean = path.indexOf('://') >= 0;
  if (uri) {
    let file: fileIo.File | undefined = undefined;
    try {
      file = fileIo.openSync(path,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      if (data.byteLength > 0) {
        fileIo.writeSync(file.fd, buf);
      }
      fileIo.fsyncSync(file.fd);
    } catch (e) {
      throw fail(e, 'cannot save this file');
    } finally {
      if (file !== undefined) {
        try {
          fileIo.closeSync(file);
        } catch (e) {
          // Already closed.
        }
      }
    }
    return mtimeOf(path);
  }
  const tmp: string = path + '.orfs-tmp';
  let file: fileIo.File | undefined = undefined;
  try {
    file = fileIo.openSync(tmp,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    if (data.byteLength > 0) {
      fileIo.writeSync(file.fd, buf);
    }
    fileIo.fsyncSync(file.fd);
    fileIo.closeSync(file);
    file = undefined;
    fileIo.renameSync(tmp, path);
  } catch (e) {
    throw fail(e, 'cannot save this file');
  } finally {
    if (file !== undefined) {
      try {
        fileIo.closeSync(file);
      } catch (e) {
        // Already closed.
      }
    }
    try {
      if (fileIo.accessSync(tmp)) {
        fileIo.unlinkSync(tmp);
      }
    } catch (e) {
      // Best effort cleanup.
    }
  }
  return mtimeOf(path);
}

function pickerFor(): picker.DocumentViewPicker {
  const ctx: common.UIAbilityContext | undefined = context();
  if (ctx !== undefined) {
    return new picker.DocumentViewPicker(ctx);
  }
  return new picker.DocumentViewPicker();
}

export async function pickFiles(max: number): Promise<string[]> {
  const options: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
  options.maxSelectNumber = max;
  const uris: string[] = await pickerFor().select(options);
  return uris;
}

export async function pickFolder(): Promise<string> {
  const options: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
  options.maxSelectNumber = 1;
  options.selectMode = picker.DocumentSelectMode.FOLDER;
  const uris: string[] = await pickerFor().select(options);
  return uris.length > 0 ? uris[0] : '';
}

// Best effort: keep a picker URI readable after a restart.  The device must
// advertise the folder-authorization capability and the app must declare
// ohos.permission.FILE_ACCESS_PERSIST; otherwise the temporary grant only
// covers this run.
export async function persistUri(uri: string): Promise<void> {
  const policies: fileShare.PolicyInfo[] = persistPolicies([uri]);
  if (policies.length === 0) {
    return;
  }
  try {
    const states: boolean[] = await fileShare.checkPersistentPermission(policies);
    const pending: fileShare.PolicyInfo[] = selectPolicies(policies, states, false);
    if (pending.length > 0) {
      await fileShare.persistPermission(pending);
      hilog.info(0x0000, 'ORStudio', 'persisted %{public}d uri(s)', pending.length);
    }
  } catch (e) {
    // Temporary permission still covers this run.
    hilog.warn(0x0000, 'ORStudio', 'persist failed: %{public}s', localErrorText(e));
  }
}

// Parking a picker URI in history is only useful if the persisted grant is
// loaded again after a restart; activate every remembered URI before the tab
// set and the recent list are restored.
export async function activateUris(uris: string[]): Promise<void> {
  const policies: fileShare.PolicyInfo[] = persistPolicies(uris);
  if (policies.length === 0) {
    return;
  }
  try {
    const states: boolean[] = await fileShare.checkPersistentPermission(policies);
    const pending: fileShare.PolicyInfo[] = selectPolicies(policies, states, true);
    if (pending.length > 0) {
      await fileShare.activatePermission(pending);
      hilog.info(0x0000, 'ORStudio', 'activated %{public}d uri(s)', pending.length);
    }
  } catch (e) {
    // A URI that was never persisted is reported when it is opened.
    hilog.warn(0x0000, 'ORStudio', 'activate failed: %{public}s', localErrorText(e));
  }
}

function persistPolicies(refs: string[]): fileShare.PolicyInfo[] {
  const out: fileShare.PolicyInfo[] = [];
  if (!canIUse('SystemCapability.FileManagement.AppFileService.FolderAuthorization')) {
    return out;
  }
  for (const ref of refs) {
    if (ref.length === 0 || !ref.startsWith('file://')) {
      continue;
    }
    const policy: fileShare.PolicyInfo = {
      uri: ref,
      operationMode: fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE
    };
    out.push(policy);
  }
  return out;
}

function selectPolicies(policies: fileShare.PolicyInfo[], states: boolean[],
                        persisted: boolean): fileShare.PolicyInfo[] {
  const out: fileShare.PolicyInfo[] = [];
  for (let i: number = 0; i < policies.length && i < states.length; i++) {
    if (states[i] === persisted) {
      out.push(policies[i]);
    }
  }
  return out;
}

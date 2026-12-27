import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import orpty from 'liborpty.so';

const TAG: string = 'ORStudio';
const ROOT_NAME: string = 'term';
const MANIFEST: string = 'term/manifest.txt';
const READY_MARKER: string = '/.ready-2';

let readyRoot: string = '';
let preparing: Promise<string> | undefined = undefined;

function context(): common.UIAbilityContext | undefined {
  return AppStorage.get<common.UIAbilityContext>('abilityContext');
}

function writeBytes(path: string, data: Uint8Array): void {
  const f: fileIo.File = fileIo.openSync(path,
    fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
  try {
    if (data.byteLength > 0) {
      const buf: ArrayBuffer = new ArrayBuffer(data.byteLength);
      new Uint8Array(buf).set(data);
      fileIo.writeSync(f.fd, buf);
    }
  } finally {
    fileIo.closeSync(f);
  }
}

function writeText(path: string, text: string): void {
  const bytes: Uint8Array = new util.TextEncoder('utf-8').encodeInto(text);
  writeBytes(path, bytes);
}

function ensureZdot(root: string): void {
  const zdot: string = root + '/zdotdir';
  if (!fileIo.accessSync(zdot)) {
    fileIo.mkdirSync(zdot, true);
  }
  const pathLine: string = 'export PATH="' + root + '/bin:$PATH"\n';
  const gitLines: string = 'export GIT_EXEC_PATH="' + root + '/libexec/git-core"\n'
    + 'export GIT_TEMPLATE_DIR="' + root + '/share/git-core/templates"\n'
    + 'export MODULE_PATH="' + root + '/lib"\n'
    + 'export LD_LIBRARY_PATH="' + root + '/lib"\n';
  writeText(zdot + '/.zshenv',
    '[ -f "$HOME/.zshenv" ] && source "$HOME/.zshenv"\n' + pathLine);
  writeText(zdot + '/.zprofile',
    '[ -f "$HOME/.zprofile" ] && source "$HOME/.zprofile"\n' + pathLine);
  writeText(zdot + '/.zshrc',
    '[ -f "$HOME/.zshrc" ] && source "$HOME/.zshrc"\n' + pathLine + gitLines);
  writeText(zdot + '/.zlogin',
    '[ -f "$HOME/.zlogin" ] && source "$HOME/.zlogin"\n' + pathLine);
}

function extract(ctx: common.UIAbilityContext, root: string): void {
  const marker: string = root + READY_MARKER;
  if (fileIo.accessSync(marker)) {
    ensureZdot(root);
    readyRoot = root;
    return;
  }
  const dec: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
  const rawManifest: Uint8Array = ctx.resourceManager.getRawFileContentSync(MANIFEST);
  const text: string = dec.decodeToString(rawManifest);
  let count: number = 0;
  for (const line of text.split('\n')) {
    if (line.length < 3 || line.charAt(1) !== '|') {
      continue;
    }
    const exec: boolean = line.charAt(0) === 'x';
    const rel: string = line.substring(2).trim();
    if (rel.length === 0) {
      continue;
    }
    const dst: string = root + '/' + rel;
    const slash: number = dst.lastIndexOf('/');
    const dir: string = slash > 0 ? dst.substring(0, slash) : root;
    if (!fileIo.accessSync(dir)) {
      fileIo.mkdirSync(dir, true);
    }
    try {
      if (!fileIo.accessSync(dst)) {
        const content: Uint8Array = ctx.resourceManager.getRawFileContentSync('term/' + rel);
        writeBytes(dst, content);
      }
      if (exec) {
        orpty.chmod(dst, 0x1ed); // 0755
      }
    } catch (e) {
      hilog.error(0x0000, TAG, 'term asset failed rel=%{public}s err=%{public}s',
        rel, JSON.stringify(e));
      throw e as Error;
    }
    count += 1;
  }
  ensureZdot(root);
  writeBytes(marker, new Uint8Array(0));
  readyRoot = root;
  hilog.info(0x0000, TAG, 'term assets ready: %{public}d files at %{public}s', count, root);
}

// Extracts the packaged zsh/git runtime into the app files directory once.
// The files must be executable inside the custom sandbox, hence chmod 0755.
export function ensureTermAssets(): Promise<string> {
  const ctx: common.UIAbilityContext | undefined = context();
  if (ctx === undefined) {
    return Promise.resolve('');
  }
  const root: string = ctx.filesDir + '/' + ROOT_NAME;
  if (readyRoot === root && fileIo.accessSync(root + READY_MARKER)) {
    return Promise.resolve(root);
  }
  if (preparing !== undefined) {
    return preparing;
  }
  preparing = new Promise<string>((resolve: (p: string) => void,
                                   reject: (e: Error) => void) => {
    setTimeout(() => {
      try {
        extract(ctx, root);
        resolve(root);
      } catch (e) {
        hilog.error(0x0000, TAG, 'term assets failed: %{public}s', JSON.stringify(e));
        reject(new Error('term assets failed'));
      } finally {
        preparing = undefined;
      }
    }, 0);
  });
  return preparing;
}

export function termBinRoot(): string {
  const ctx: common.UIAbilityContext | undefined = context();
  return ctx === undefined ? '' : ctx.filesDir + '/' + ROOT_NAME;
}

import { hilog } from '@kit.PerformanceAnalysisKit';
import { baseName, exists, listDir, localPathOf, readFile, writeFile, makeDir, joinPath, pickFolder } from './LocalFs';
import {
  orfsExampleRoot, orfsPdkRoot, orfsRuntimeRoot, filesRoot, orfsVersion,
  ensureExampleMakefile
} from './OrfsAssets';
import { execShell, quoteArg } from './ShellExec';

const TAG: string = 'ORStudio';
const META: string = 'project.json';
const CURRENT_FILE: string = '/orfs-project-current.txt';

export class ProjectInfo {
  root: string = '';
  name: string = '';
  designName: string = '';
  createdFrom: string = 'template:sky130hd-gcd';
  platformName: string = 'sky130hd';
  platformSource: string = 'builtin'; // builtin | external | imported
  platformDir: string = '';
  platformUri: string = '';
  externalRtl: string[] = [];
  externalRtlUris: string[] = [];
  sdcOverride: string = '';
  sdcUri: string = '';
  configPath: string = 'config.mk';
  flowVariant: string = 'base';
}

function decodeText(bytes: Uint8Array): string {
  let s: string = '';
  for (let i: number = 0; i < bytes.byteLength; i++) {
    s += String.fromCharCode(bytes[i]);
  }
  return s;
}

function readText(path: string, max: number = 262144): string {
  try {
    const r = readFile(path, max);
    return decodeText(r.data);
  } catch (e) {
    return '';
  }
}

function writeText(path: string, text: string): void {
  const bytes: Uint8Array = new Uint8Array(text.length);
  for (let i: number = 0; i < text.length; i++) {
    bytes[i] = text.charCodeAt(i) & 0xff;
  }
  writeFile(path, 0, bytes);
}

function jsonEscape(s: string): string {
  return s.replace(/\\/g, '\\\\').replace(/"/g, '\\"').replace(/\n/g, '\\n');
}

function jsonValue(text: string, key: string): string {
  const needle: string = '"' + key + '"';
  const i: number = text.indexOf(needle);
  if (i < 0) {
    return '';
  }
  const colon: number = text.indexOf(':', i + needle.length);
  if (colon < 0) {
    return '';
  }
  const q: number = text.indexOf('"', colon + 1);
  if (q < 0) {
    return '';
  }
  let out: string = '';
  let j: number = q + 1;
  while (j < text.length) {
    const ch: string = text.charAt(j);
    if (ch === '\\' && j + 1 < text.length) {
      const nx: string = text.charAt(j + 1);
      if (nx === 'n') {
        out += '\n';
      } else if (nx === '"') {
        out += '"';
      } else if (nx === '\\') {
        out += '\\';
      } else {
        out += nx;
      }
      j += 2;
      continue;
    }
    if (ch === '"') {
      break;
    }
    out += ch;
    j += 1;
  }
  return out;
}

function jsonStringArray(text: string, key: string): string[] {
  const out: string[] = [];
  const needle: string = '"' + key + '"';
  const i: number = text.indexOf(needle);
  if (i < 0) {
    return out;
  }
  const lb: number = text.indexOf('[', i + needle.length);
  if (lb < 0) {
    return out;
  }
  const rb: number = text.indexOf(']', lb + 1);
  if (rb < 0) {
    return out;
  }
  const body: string = text.substring(lb + 1, rb);
  let j: number = 0;
  while (j < body.length) {
    const q: number = body.indexOf('"', j);
    if (q < 0) {
      break;
    }
    let val: string = '';
    let k: number = q + 1;
    while (k < body.length) {
      const ch: string = body.charAt(k);
      if (ch === '\\' && k + 1 < body.length) {
        const nx: string = body.charAt(k + 1);
        if (nx === 'n') {
          val += '\n';
        } else if (nx === '"') {
          val += '"';
        } else if (nx === '\\') {
          val += '\\';
        } else {
          val += nx;
        }
        k += 2;
        continue;
      }
      if (ch === '"') {
        break;
      }
      val += ch;
      k += 1;
    }
    out.push(val);
    j = k + 1;
  }
  return out;
}

function serializeProject(p: ProjectInfo): string {
  const lines: string[] = [];
  lines.push('{');
  lines.push('  "schemaVersion": 1,');
  lines.push('  "name": "' + jsonEscape(p.name) + '",');
  lines.push('  "designName": "' + jsonEscape(p.designName) + '",');
  lines.push('  "createdFrom": "' + jsonEscape(p.createdFrom) + '",');
  lines.push('  "platform": {');
  lines.push('    "name": "' + jsonEscape(p.platformName) + '",');
  lines.push('    "source": "' + jsonEscape(p.platformSource) + '",');
  lines.push('    "platformDir": "' + jsonEscape(p.platformDir) + '",');
  lines.push('    "uri": "' + jsonEscape(p.platformUri) + '"');
  lines.push('  },');
  lines.push('  "rtl": [{"source": "project", "path": "rtl"}],');
  lines.push('  "externalRtl": ' + serializeStrings(p.externalRtl) + ',');
  lines.push('  "externalRtlUris": ' + serializeStrings(p.externalRtlUris) + ',');
  lines.push('  "sdcOverride": "' + jsonEscape(p.sdcOverride) + '",');
  lines.push('  "sdcUri": "' + jsonEscape(p.sdcUri) + '",');
  lines.push('  "configPath": "' + jsonEscape(p.configPath) + '",');
  lines.push('  "flowVariant": "' + jsonEscape(p.flowVariant) + '"');
  lines.push('}');
  return lines.join('\n') + '\n';
}

function serializeStrings(arr: string[]): string {
  const parts: string[] = [];
  for (const s of arr) {
    parts.push('"' + jsonEscape(s) + '"');
  }
  return '[' + parts.join(', ') + ']';
}

export function readMeta(root: string): ProjectInfo {
  const p: ProjectInfo = new ProjectInfo();
  p.root = root;
  const text: string = readText(joinPath(root, META));
  if (text.length > 0) {
    const name: string = jsonValue(text, 'name');
    p.name = name.length > 0 ? name : baseOf(root);
    p.designName = jsonValue(text, 'designName');
    p.createdFrom = jsonValue(text, 'createdFrom');
    p.platformName = jsonValue(text, 'name'); // careful: platform object's name comes after top-level; override below
    p.platformSource = jsonValue(text, 'source');
    p.platformDir = jsonValue(text, 'platformDir');
    p.platformUri = jsonValue(text, 'uri');
    const pname: string = platformValue(text, 'name');
    if (pname.length > 0) {
      p.platformName = pname;
    }
    p.externalRtl = jsonStringArray(text, 'externalRtl');
    p.externalRtlUris = jsonStringArray(text, 'externalRtlUris');
    p.sdcOverride = jsonValue(text, 'sdcOverride');
    p.sdcUri = jsonValue(text, 'sdcUri');
    p.flowVariant = jsonValue(text, 'flowVariant');
    if (p.flowVariant.length === 0) {
      p.flowVariant = 'base';
    }
  }
  if (p.name.length === 0) {
    p.name = baseOf(root);
  }
  if (p.designName.length === 0) {
    p.designName = configValue(joinPath(root, p.configPath), 'DESIGN_NAME');
  }
  if (p.platformName.length === 0 || p.platformSource.length === 0) {
    const cp: string = configValue(joinPath(root, p.configPath), 'PLATFORM');
    if (p.platformName.length === 0) {
      p.platformName = cp.length > 0 ? cp : 'sky130hd';
    }
    if (p.platformSource.length === 0) {
      p.platformSource = 'builtin';
    }
  }
  if (p.createdFrom.length === 0) {
    p.createdFrom = 'template:sky130hd-gcd';
  }
  return p;
}

function platformValue(text: string, key: string): string {
  const p: number = text.indexOf('"platform"');
  if (p < 0) {
    return '';
  }
  const rest: string = text.substring(p);
  return jsonValue(rest, key);
}

function baseOf(path: string): string {
  const slash: number = path.lastIndexOf('/');
  return slash >= 0 ? path.substring(slash + 1) : path;
}

function configValue(path: string, key: string): string {
  const text: string = readText(path);
  for (const raw of text.split('\n')) {
    const line: string = raw.trim();
    if (!line.startsWith('export ') && !line.startsWith('PLATFORM') && !line.startsWith('DESIGN')) {
      // still allow plain KEY = value
    }
    const eq: number = line.indexOf('=');
    if (eq < 0) {
      continue;
    }
    let lhs: string = line.substring(0, eq).trim();
    if (lhs.startsWith('export ')) {
      lhs = lhs.substring(7).trim();
    }
    if (lhs === key) {
      let rhs: string = line.substring(eq + 1).trim();
      const hash: number = rhs.indexOf('#');
      if (hash >= 0) {
        rhs = rhs.substring(0, hash).trim();
      }
      if ((rhs.startsWith('"') && rhs.endsWith('"')) || (rhs.startsWith("'") && rhs.endsWith("'"))) {
        rhs = rhs.substring(1, rhs.length - 1);
      }
      return rhs;
    }
  }
  return '';
}

export function writeMeta(p: ProjectInfo): void {
  writeText(joinPath(p.root, META), serializeProject(p));
}

export function saveCurrentProject(root: string): void {
  const fr: string = filesRoot();
  if (fr.length === 0) {
    return;
  }
  writeText(fr + CURRENT_FILE, root + '\n');
}

export function loadCurrentProject(): ProjectInfo | undefined {
  const fr: string = filesRoot();
  if (fr.length === 0) {
    return undefined;
  }
  const path: string = readText(fr + CURRENT_FILE).trim();
  if (path.length === 0 || !exists(joinPath(path, META))) {
    return undefined;
  }
  return loadProjectAt(path);
}

export function loadProjectAt(root: string): ProjectInfo | undefined {
  if (root.length === 0 || !exists(joinPath(root, META))) {
    return undefined;
  }
  const p: ProjectInfo = readMeta(root);
  if (p.createdFrom.indexOf('template:') === 0) {
    ensureExampleMakefile(root);
  }
  return p;
}

export const EXAMPLE_GCD: string = 'sky130hd-gcd';
export const EXAMPLE_IBEX: string = 'sky130hd-ibex';

export function exampleProjectDir(exampleId: string = EXAMPLE_GCD): string {
  const id: string = exampleId.length > 0 ? exampleId : EXAMPLE_GCD;
  return joinPath(orfsExampleRoot(), id);
}

export async function openExampleProject(exampleId: string = EXAMPLE_GCD):
  Promise<ProjectInfo | undefined> {
  const dir: string = exampleProjectDir(exampleId);
  if (!exists(joinPath(dir, META))) {
    return undefined;
  }
  const p: ProjectInfo | undefined = loadProjectAt(dir);
  if (p === undefined) {
    return undefined;
  }
  saveCurrentProject(dir);
  return p;
}

function shellCopyTree(src: string, dst: string): Promise<number> {
  const parent: string = dst.substring(0, dst.lastIndexOf('/'));
  const cmd: string = '/bin/mkdir -p ' + quoteArg(parent)
    + ' && /bin/cp -rf ' + quoteArg(src) + ' ' + quoteArg(dst);
  return execShell(cmd, parent, 120000);
}

function shellCopyTreeInto(src: string, dst: string): Promise<number> {
  const cmd: string = '/bin/mkdir -p ' + quoteArg(dst)
    + ' && /bin/cp -rf ' + quoteArg(src + '/.') + ' ' + quoteArg(dst + '/');
  return execShell(cmd, dst, 120000);
}

function nextProjectName(prefix: string): string {
  const root: string = filesRoot() + '/projects';
  for (let i: number = 1; i < 1000; i++) {
    const name: string = i === 1 ? prefix : prefix + '-' + i.toString();
    if (!exists(root + '/' + name)) {
      return name;
    }
  }
  return prefix + '-' + Date.now().toString();
}

// Copies the bundled example template into a fresh writable project.
// A user-selected destination folder is used directly as the project root;
// otherwise a new folder is created under the sandbox projects directory.
export async function createProjectFromExample(exampleId: string = EXAMPLE_GCD,
                                               destination: string = ''):
  Promise<ProjectInfo | undefined> {
  const id: string = exampleId.length > 0 ? exampleId : EXAMPLE_GCD;
  const src: string = exampleProjectDir(id);
  if (!exists(joinPath(src, META))) {
    return undefined;
  }
  const prefix: string = id.indexOf('ibex') >= 0 ? 'ibex-project' : 'gcd-project';
  let dst: string = '';
  let name: string = '';
  let intoExisting: boolean = false;
  if (destination.length > 0) {
    dst = localPathOf(destination);
    if (dst.length === 0 || !exists(dst)) {
      return undefined;
    }
    name = baseName(dst);
    if (name.length === 0) {
      name = prefix;
    }
    intoExisting = true;
  } else {
    name = nextProjectName(prefix);
    const root: string = filesRoot() + '/projects';
    makeDir(root);
    dst = root + '/' + name;
  }
  const code: number = intoExisting
    ? await shellCopyTreeInto(src, dst) : await shellCopyTree(src, dst);
  if (code !== 0) {
    hilog.warn(0x0000, TAG, 'copy example failed code=%{public}d', code);
    return undefined;
  }
  const p: ProjectInfo = readMeta(dst);
  p.root = dst;
  p.name = name;
  p.createdFrom = 'template:' + id;
  writeMeta(p);
  saveCurrentProject(dst);
  return p;
}

export function openExternalProject(folder: string): ProjectInfo | undefined {
  const real: string = localPathOf(folder);
  if (!exists(real)) {
    return undefined;
  }
  if (!exists(joinPath(real, META))) {
    if (!exists(joinPath(real, 'config.mk'))) {
      return undefined;
    }
  }
  const p: ProjectInfo = readMeta(real);
  p.root = real;
  writeMeta(p);
  saveCurrentProject(real);
  return p;
}

export function pickExternalProjectFolder(): Promise<string> {
  return pickFolder();
}

export function projectPdkDir(p: ProjectInfo): string {
  if (p.platformSource === 'external' || p.platformSource === 'imported') {
    if (p.platformDir.length > 0) {
      return p.platformDir;
    }
    return joinPath(p.root, 'pdk/' + p.platformName);
  }
  return joinPath(orfsPdkRoot(), p.platformName);
}

export function validateProject(p: ProjectInfo): string {
  if (p.root.length === 0 || !exists(p.root)) {
    return 'Project folder is missing.';
  }
  if (!exists(joinPath(p.root, p.configPath))) {
    return 'config.mk is missing in the project.';
  }
  if (p.designName.length === 0) {
    return 'DESIGN_NAME is missing in config.mk.';
  }
  if (p.platformName.length === 0) {
    return 'PLATFORM is missing in config.mk.';
  }
  const pdk: string = projectPdkDir(p);
  if (!exists(pdk) || !exists(joinPath(pdk, 'config.mk'))) {
    return 'PDK folder is missing: ' + pdk;
  }
  if (p.platformSource === 'external') {
    const extName: string = configValue(joinPath(pdk, 'config.mk'), 'PLATFORM');
    if (extName.length > 0) {
      p.platformName = extName;
    }
  }
  for (const rtl of p.externalRtl) {
    if (!exists(rtl)) {
      return 'External RTL is missing: ' + rtl;
    }
  }
  if (p.sdcOverride.length > 0 && !exists(p.sdcOverride)) {
    return 'External SDC is missing: ' + p.sdcOverride;
  }
  if (p.externalRtl.length === 0 && p.sdcOverride.length === 0) {
    // project files are checked loosely; make itself will report missing RTL/SDC
    if (!exists(joinPath(p.root, 'rtl')) && !exists(joinPath(p.root, 'constraint.sdc'))) {
      return 'No project rtl/ or constraint.sdc found.';
    }
  }
  return '';
}

export async function bindExternalPdk(p: ProjectInfo, uri: string): Promise<string> {
  const real: string = localPathOf(uri);
  if (!exists(joinPath(real, 'config.mk'))) {
    return 'Selected folder is not an ORFS platform (config.mk missing).';
  }
  const name: string = configValue(joinPath(real, 'config.mk'), 'PLATFORM');
  if (name.length === 0) {
    return 'Platform config.mk does not define PLATFORM.';
  }
  p.platformName = name;
  p.platformSource = 'external';
  p.platformDir = real;
  p.platformUri = uri;
  writeMeta(p);
  return '';
}

export async function importExternalPdk(p: ProjectInfo, uri: string): Promise<string> {
  const real: string = localPathOf(uri);
  if (!exists(joinPath(real, 'config.mk'))) {
    return 'Selected folder is not an ORFS platform (config.mk missing).';
  }
  const name: string = configValue(joinPath(real, 'config.mk'), 'PLATFORM');
  if (name.length === 0) {
    return 'Platform config.mk does not define PLATFORM.';
  }
  const targetParent: string = joinPath(p.root, 'pdk');
  makeDir(targetParent);
  const target: string = joinPath(targetParent, name);
  if (exists(target)) {
    await execShell('/bin/rm -rf ' + quoteArg(target), targetParent, 60000);
  }
  const cmd: string = '/bin/mkdir -p ' + quoteArg(targetParent)
    + ' && /bin/cp -rf ' + quoteArg(real) + ' ' + quoteArg(target);
  const code: number = await execShell(cmd, targetParent, 300000);
  if (code !== 0) {
    return 'Importing PDK failed (code ' + code.toString() + ').';
  }
  p.platformName = name;
  p.platformSource = 'imported';
  p.platformDir = target;
  p.platformUri = '';
  writeMeta(p);
  return '';
}

export function addExternalRtl(p: ProjectInfo, uri: string): void {
  const real: string = localPathOf(uri);
  if (real.length === 0) {
    return;
  }
  let found: boolean = false;
  for (const s of p.externalRtl) {
    if (s === real) {
      found = true;
    }
  }
  if (!found) {
    p.externalRtl.push(real);
    p.externalRtlUris.push(uri);
    writeMeta(p);
  }
}

export function importRtl(p: ProjectInfo, uri: string): Promise<string> {
  const real: string = localPathOf(uri);
  const name: string = baseOf(real);
  const rtlDir: string = joinPath(p.root, 'rtl');
  const cmd: string = '/bin/mkdir -p ' + quoteArg(rtlDir)
    + ' && /bin/cp -rf ' + quoteArg(real) + ' ' + quoteArg(joinPath(rtlDir, name));
  return execShell(cmd, rtlDir, 120000).then((code: number) => {
    if (code !== 0) {
      return 'Importing RTL failed.';
    }
    return '';
  });
}

export function setExternalSdc(p: ProjectInfo, uri: string): void {
  const real: string = localPathOf(uri);
  if (real.length === 0) {
    return;
  }
  p.sdcOverride = real;
  p.sdcUri = uri;
  writeMeta(p);
}

function makeEscape(s: string): string {
  return s.replace(/ /g, '\\ ').replace(/\$/g, '$$$$').replace(/#/g, '\\#');
}

export function generateDesignConfig(p: ProjectInfo): string {
  const genDir: string = joinPath(p.root, 'build/generated');
  makeDir(genDir);
  const pdir: string = makeEscape(p.root);
  const lines: string[] = [];
  lines.push('# Auto-generated by OpenRoad Studio. Do not edit.');
  lines.push('PROJECT_DIR := ' + pdir);
  lines.push('DESIGN_DIR := $(PROJECT_DIR)');
  lines.push('DESIGN_HOME := $(PROJECT_DIR)');
  lines.push('export PROJECT_DIR DESIGN_DIR DESIGN_HOME');
  lines.push('include $(PROJECT_DIR)/' + p.configPath);
  lines.push('export PLATFORM := ' + makeEscape(p.platformName));
  const pdkDir: string = projectPdkDir(p);
  if (p.platformSource !== 'builtin') {
    lines.push('export PLATFORM_DIR := ' + makeEscape(pdkDir));
  } else {
    // runtime passes PLATFORM_HOME; avoid leaking an old external override
  }
  if (p.externalRtl.length > 0) {
    const paths: string[] = [];
    for (const r of p.externalRtl) {
      paths.push(makeEscape(r));
    }
    lines.push('export VERILOG_FILES += ' + paths.join(' '));
  }
  if (p.sdcOverride.length > 0) {
    lines.push('export SDC_FILE := ' + makeEscape(p.sdcOverride));
  }
  const out: string = joinPath(genDir, 'design-config.mk');
  writeText(out, lines.join('\n') + '\n');
  return out;
}

export function projectMarkerVersion(): string {
  return orfsVersion();
}

import { common, Want } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import orpty from 'liborpty.so';
import { ensureTermAssets, termBinRoot } from './TermAssets';
import { ensureRuntime, ensurePdks, orfsRuntimeRoot, orfsPdkRoot } from './OrfsAssets';
import { sandboxHome, exists, joinPath, makeDir, writeFile } from './LocalFs';
import { execShell, quoteArg } from './ShellExec';
import {
  ProjectInfo, validateProject, generateDesignConfig, projectPdkDir
} from './ProjectService';
import { SessionManager } from '../model/SessionManager';
import { applyOpenRoadGuiFont } from './FontSettings';

const TAG: string = 'ORStudio';
const DECODER: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
let launching: boolean = false;

export function stageGuiTarget(stage: string): string {
  return stage === 'finish' ? 'final' : stage;
}

export function resultDirOf(p: ProjectInfo): string {
  return joinPath(p.root, 'build/results/' + p.platformName + '/' + p.designName + '/' + p.flowVariant);
}

// Latest available ODB checkpoint, in reverse flow order.
export function findGuiTarget(p: ProjectInfo): string {
  const dir: string = resultDirOf(p);
  const candidates: string[] = [
    '6_final.odb', '5_route.odb', '4_cts.odb', '3_place.odb', '2_floorplan.odb', '1_synth.odb'
  ];
  const targets: string[] = ['final', 'route', 'cts', 'place', 'floorplan', 'synth'];
  for (let i: number = 0; i < candidates.length; i++) {
    if (exists(joinPath(dir, candidates[i]))) {
      return targets[i];
    }
  }
  return '';
}

function readTail(path: string, maxBytes: number = 3000): string {
  try {
    const st: fileIo.Stat = fileIo.statSync(path);
    const size: number = Number(st.size);
    if (size <= 0) {
      return '';
    }
    const start: number = Math.max(0, size - maxBytes);
    const want: number = size - start;
    const f: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
      const buf: ArrayBuffer = new ArrayBuffer(want);
      const n: number = fileIo.readSync(f.fd, buf, { offset: start, length: want });
      if (n <= 0) {
        return '';
      }
      return DECODER.decodeToString(new Uint8Array(buf, 0, n));
    } finally {
      fileIo.closeSync(f);
    }
  } catch (e) {
    return '';
  }
}

function decodeAscii(bytes: Uint8Array): string {
  let s: string = '';
  for (let i: number = 0; i < bytes.byteLength; i++) {
    s += String.fromCharCode(bytes[i]);
  }
  return s;
}

function envPrefix(p: ProjectInfo, port: number): string {
  const rt: string = orfsRuntimeRoot();
  const pdkHome: string = orfsPdkRoot();
  const pdkDir: string = projectPdkDir(p);
  const home: string | undefined = AppStorage.get<string>('shellHome');
  const homeDir: string = home !== undefined && home.length > 0 ? home : sandboxHome();
  const termRoot: string = termBinRoot();
  const path: string = rt + '/bin'
    + (termRoot.length > 0 ? ':' + termRoot + '/bin' : '')
    + ':/system/bin:/usr/bin:/bin';
  return 'export PATH=' + quoteArg(path)
    + '; export LD_LIBRARY_PATH=' + quoteArg(rt + '/lib'
      + (termRoot.length > 0 ? ':' + termRoot + '/lib' : ''))
    + '; export PYTHONHOME=' + quoteArg(rt + '/python')
    + '; export PYTHONPATH=' + quoteArg(rt + '/python/lib/python3.15:' + rt + '/python/lib/python3.15/site-packages')
    + '; export HOME=' + quoteArg(homeDir)
    + '; export LANG=C; export LC_ALL=C'
    + '; export TMPDIR=' + quoteArg(joinPath(p.root, 'build/tmp'))
    + '; export FLOW_HOME=' + quoteArg(rt + '/flow')
    + '; export PLATFORM_HOME=' + quoteArg(pdkHome)
    + (p.platformSource !== 'builtin' ? '; export PLATFORM_DIR=' + quoteArg(pdkDir) : '')
    + '; export DESIGN_HOME=' + quoteArg(p.root)
    + '; export DESIGN_DIR=' + quoteArg(p.root)
    + '; export WORK_HOME=' + quoteArg(joinPath(p.root, 'build'))
    + '; export OPENROAD_EXE=' + quoteArg(rt + '/bin/openroad')
    + '; export OPENSTA_EXE=' + quoteArg(rt + '/bin/sta')
    + '; export YOSYS_EXE=' + quoteArg(rt + '/bin/yosys')
    + '; export PYTHON_EXE=' + quoteArg(rt + '/bin/python3')
    + '; export SHELL=' + quoteArg(rt + '/bin/bash')
    + (termRoot.length > 0
      ? '; export GIT_EXEC_PATH=' + quoteArg(termRoot + '/libexec/git-core')
        + '; export GIT_TEMPLATE_DIR=' + quoteArg(termRoot + '/share/git-core/templates')
      : '')
    + '; export QT_PLUGIN_PATH=' + quoteArg(rt + '/plugins')
    + '; export QT_QPA_PLATFORM_PLUGIN_PATH=' + quoteArg(rt + '/plugins/platforms')
    + '; export QT_QPA_FONTDIR=/system/fonts'
    + '; export OPENROAD_USE_VIEWER=1'
    + '; export OPENROAD_VIEWER_PORT=' + port.toString()
    + '; export OPENROAD_VIEWER_BUNDLE=com.example.OpenRoad.Studio'
    + '; export OPENROAD_VIEWER_ABILITY=EntryAbility';
}

function makeCommand(p: ProjectInfo, designConfig: string, target: string, logPath: string): string {
  const rt: string = orfsRuntimeRoot();
  const pdkHome: string = orfsPdkRoot();
  const args: string[] = [];
  args.push('--file=' + quoteArg(rt + '/flow/Makefile'));
  args.push('DESIGN_CONFIG=' + quoteArg(designConfig));
  args.push('WORK_HOME=' + quoteArg(joinPath(p.root, 'build')));
  args.push('FLOW_HOME=' + quoteArg(rt + '/flow'));
  args.push('PLATFORM_HOME=' + quoteArg(pdkHome));
  args.push('DESIGN_HOME=' + quoteArg(p.root));
  args.push('SHELL=' + quoteArg(rt + '/bin/bash'));
  args.push('OPENROAD_EXE=' + quoteArg(rt + '/bin/openroad'));
  args.push('OPENSTA_EXE=' + quoteArg(rt + '/bin/sta'));
  args.push('YOSYS_EXE=' + quoteArg(rt + '/bin/yosys'));
  args.push('PYTHON_EXE=' + quoteArg(rt + '/bin/python3'));
  args.push('NUM_CORES=4');
  // Empty value makes variables.mk keep QT_QPA_PLATFORM empty, so gui.cpp
  // selects the OHOS QPA plugin and connects to our viewer port.
  args.push('QT_QPA_PLATFORM=');
  args.push('gui_' + target);
  return 'cd ' + quoteArg(p.root) + ' && ' + quoteArg(rt + '/bin/make') + ' '
    + args.join(' ') + ' > ' + quoteArg(logPath) + ' 2>&1';
}

// Launches `make gui_<target>` in a hidden PTY with the existing viewer port.
// `openroad -gui` connects back to SessionManager, which opens the GUI window.
export async function launchProjectGui(p: ProjectInfo, target: string): Promise<string> {
  if (launching) {
    return 'GUI launch already in progress.';
  }
  const err: string = validateProject(p);
  if (err.length > 0) {
    return err;
  }
  const wantTarget: string = target.length > 0 ? target : findGuiTarget(p);
  if (wantTarget.length === 0) {
    return 'No flow result is available yet. Run a stage first.';
  }
  launching = true;
  try {
    const okRt: boolean = await ensureRuntime();
    if (!okRt) {
      launching = false;
      return 'ORFS runtime is not prepared.';
    }
    if (p.platformSource === 'builtin') {
      const okPdk: boolean = await ensurePdks();
      if (!okPdk) {
        launching = false;
        return 'PDK pack is not prepared.';
      }
    }
    const designConfig: string = generateDesignConfig(p);
    const logsDir: string = joinPath(p.root, 'build/logs/flow');
    makeDir(joinPath(p.root, 'build/tmp'));
    makeDir(logsDir);
    const logPath: string = joinPath(logsDir, 'gui-' + wantTarget + '.log');
    const termRoot: string = await ensureTermAssets();
    if (termRoot.length === 0) {
      launching = false;
      return 'Terminal runtime unavailable.';
    }
    const port: number = await SessionManager.instance().allocateViewerPort();
    const home: string | undefined = AppStorage.get<string>('shellHome');
    const homeDir: string = home !== undefined && home.length > 0 ? home : sandboxHome();
    applyOpenRoadGuiFont(homeDir);
    const handle: number = orpty.open(120, 40, p.root, homeDir, port, termRoot);
    if (handle < 0) {
      launching = false;
      return 'Cannot start GUI helper shell.';
    }
    const command: string = envPrefix(p, port) + '; '
      + makeCommand(p, designConfig, wantTarget, logPath) + '; echo __ORFS_GUI_DONE__$?\n';
    let outBuf: string = '';
    let sent: boolean = false;
    let finished: boolean = false;
    let exitCode: number = -1;
    const marker: string = '__ORFS_GUI_DONE__';
    const startMs: number = Date.now();
    let resolveInitial: ((v: string) => void) | undefined = undefined;
    const initial: Promise<string> = new Promise<string>((resolve: (v: string) => void) => {
      resolveInitial = resolve;
    });
    const timer: number = setInterval(() => {
      if (!sent && Date.now() - startMs >= 350) {
        sent = true;
        const bytes: Uint8Array = new Uint8Array(command.length);
        for (let i: number = 0; i < command.length; i++) {
          bytes[i] = command.charCodeAt(i) & 0xff;
        }
        const ab: ArrayBuffer = new ArrayBuffer(bytes.byteLength);
        new Uint8Array(ab).set(bytes);
        orpty.write(handle, ab);
      }
      let chunk: ArrayBuffer | null = orpty.read(handle);
      while (chunk !== null) {
        outBuf += decodeAscii(new Uint8Array(chunk));
        if (outBuf.length > 65536) {
          outBuf = outBuf.substring(outBuf.length - 32768);
        }
        chunk = orpty.read(handle);
      }
      if (sent) {
        let pos: number = outBuf.indexOf(marker);
        while (pos >= 0) {
          const after: string = outBuf.substring(pos + marker.length);
          const m: RegExpMatchArray | null = after.match(/^(\d+)/);
          if (m !== null) {
            exitCode = Number.parseInt(m[1], 10);
            finished = true;
            break;
          }
          pos = outBuf.indexOf(marker, pos + 1);
        }
        const ex: number = orpty.exited(handle);
        if (ex >= 0) {
          exitCode = ex;
          finished = true;
        }
      }
      if (finished) {
        clearInterval(timer);
        try {
          orpty.close(handle);
        } catch (e) {
          // ignore
        }
        launching = false;
        if (resolveInitial !== undefined) {
          const cb: (v: string) => void = resolveInitial;
          resolveInitial = undefined;
          if (exitCode !== 0) {
            cb('GUI exited with code ' + exitCode.toString() + '. See logs/flow/gui-'
              + wantTarget + '.log');
          } else {
            cb('');
          }
        }
        return;
      }
      if (resolveInitial !== undefined && Date.now() - startMs >= 2500) {
        // Still running after the startup grace period: the GUI is up.
        const cb: (v: string) => void = resolveInitial;
        resolveInitial = undefined;
        cb('');
      }
      if (Date.now() - startMs > 6 * 3600 * 1000) {
        clearInterval(timer);
        try {
          orpty.close(handle);
        } catch (e) {
          // ignore
        }
        launching = false;
        if (resolveInitial !== undefined) {
          const cb2: (v: string) => void = resolveInitial;
          resolveInitial = undefined;
          cb2('GUI launch timed out.');
        }
      }
    }, 150);
    return await initial;
  } catch (e) {
    launching = false;
    hilog.warn(0x0000, TAG, 'launch gui failed');
    return 'GUI launch failed: ' + e.toString();
  }
}


const GDS_PREVIEW_PY: string = `import sys, base64, os
import klayout.lay as lay

gds = sys.argv[1]
out = sys.argv[2]
lv = lay.LayoutView()
lv.load_layout(gds, 0)
lv.max_hier()
try:
    lv.zoom_fit()
except Exception:
    pass
w, h = 1400, 1000
img = lv.get_pixels(w, h)
png = out + '.png'
img.write_png(png)
with open(png, 'rb') as f:
    b64 = base64.b64encode(f.read()).decode('ascii')
html = """<!doctype html>
<html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<style>
html,body{margin:0;height:100%;background:#111;color:#ddd;overflow:hidden;font-family:sans-serif}
#bar{height:34px;display:flex;align-items:center;gap:10px;padding:0 12px;background:#252526;border-bottom:1px solid #333;font-size:12px}
button{background:#3a3d41;color:#ddd;border:0;border-radius:3px;padding:4px 10px;font-size:12px}
#stage{position:absolute;left:0;right:0;top:34px;bottom:0;overflow:hidden;cursor:grab}
#stage.drag{cursor:grabbing}
#img{position:absolute;left:50%;top:50%;transform-origin:center center;user-select:none;-webkit-user-drag:none;image-rendering:auto}
</style></head><body>
<div id="bar"><span id="name"></span><span style="flex:1"></span>
<button onclick="zoom(1.25)">+</button><button onclick="zoom(0.8)">-</button><button onclick="reset()">Fit</button>
<span id="pct">100%</span></div>
<div id="stage"><img id="img" src="data:image/png;base64,__PNG__"></div>
<script>
const img=document.getElementById('img'),stage=document.getElementById('stage'),pct=document.getElementById('pct');
let s=1,tx=0,ty=0,drag=false,lx=0,ly=0;
function apply(){img.style.transform='translate(-50%,-50%) translate('+tx+'px,'+ty+'px) scale('+s+')';pct.textContent=Math.round(s*100)+'%';}
function zoom(k){s=Math.max(0.1,Math.min(20,s*k));apply();}
function reset(){s=1;tx=0;ty=0;apply();}
stage.addEventListener('wheel',e=>{e.preventDefault();zoom(e.deltaY<0?1.15:0.87);},{passive:false});
stage.addEventListener('pointerdown',e=>{drag=true;lx=e.clientX;ly=e.clientY;stage.classList.add('drag');stage.setPointerCapture(e.pointerId);});
stage.addEventListener('pointermove',e=>{if(!drag)return;tx+=e.clientX-lx;ty+=e.clientY-ly;lx=e.clientX;ly=e.clientY;apply();});
stage.addEventListener('pointerup',e=>{drag=false;stage.classList.remove('drag');});
const d=new Date();
document.getElementById('name').textContent=__NAME__+' ('+d.toLocaleTimeString()+')';
apply();
</script></body></html>"""
html = html.replace('__PNG__', b64).replace('__NAME__', repr(os.path.basename(gds)))
with open(out, 'w', encoding='utf-8') as f:
    f.write(html)
`;

function writeTextFile(path: string, text: string): void {
  const bytes: Uint8Array = new Uint8Array(text.length);
  for (let i: number = 0; i < text.length; i++) {
    bytes[i] = text.charCodeAt(i) & 0xff;
  }
  writeFile(path, 0, bytes);
}

function openGdsWindow(htmlPath: string, title: string): void {
  const ctx: common.UIAbilityContext | undefined =
    AppStorage.get<common.UIAbilityContext>('abilityContext');
  if (ctx === undefined) {
    return;
  }
  AppStorage.setOrCreate('pendingGdsHtml', htmlPath);
  AppStorage.setOrCreate('pendingGdsTitle', title);
  const want: Want = {
    bundleName: 'com.example.OpenRoad.Studio',
    abilityName: 'GuiAbility',
    parameters: { 'gdsHtml': htmlPath, 'gdsTitle': title }
  };
  ctx.startAbility(want).catch((e: Object) => {
    hilog.warn(0x0000, TAG, 'start GDS viewer failed');
  });
}

// Full flow result is a GDS file.  OpenROAD's GUI reads ODB, so render the
// final GDS through the bundled KLayout Python module and show it in a
// dedicated GUI window with pan/zoom.
export async function openFinalGds(p: ProjectInfo): Promise<string> {
  const gds: string = joinPath(resultDirOf(p), '6_final.gds');
  if (!exists(gds)) {
    return 'Final GDS not found: ' + gds;
  }
  const okRt: boolean = await ensureRuntime();
  if (!okRt) {
    return 'ORFS runtime is not prepared.';
  }
  try {
    const genDir: string = joinPath(p.root, 'build/generated');
    makeDir(genDir);
    const script: string = joinPath(genDir, 'gds_preview.py');
    const html: string = joinPath(genDir, '6_final_gds.html');
    writeTextFile(script, GDS_PREVIEW_PY);
    const rt: string = orfsRuntimeRoot();
    const cmd: string = 'export PATH=' + quoteArg(rt + '/bin:/system/bin:/usr/bin:/bin')
      + '; export LD_LIBRARY_PATH=' + quoteArg(rt + '/lib')
      + '; export PYTHONHOME=' + quoteArg(rt + '/python')
      + '; export PYTHONPATH=' + quoteArg(rt + '/python/lib/python3.15:' + rt + '/python/lib/python3.15/site-packages')
      + '; export QT_QPA_PLATFORM=offscreen'
      + '; export QT_PLUGIN_PATH=' + quoteArg(rt + '/plugins')
      + '; export QT_QPA_PLATFORM_PLUGIN_PATH=' + quoteArg(rt + '/plugins/platforms')
      + '; ' + quoteArg(rt + '/bin/python3') + ' ' + quoteArg(script)
      + ' ' + quoteArg(gds) + ' ' + quoteArg(html);
    const code: number = await execShell(cmd, genDir, 180000);
    if (code !== 0 || !exists(html)) {
      return 'GDS preview failed (code ' + code.toString() + ').';
    }
    openGdsWindow(html, 'OpenROAD - ' + p.designName + ' (6_final.gds)');
    return '';
  } catch (e) {
    hilog.warn(0x0000, TAG, 'open final gds failed');
    return 'GDS preview failed: ' + e.toString();
  }
}

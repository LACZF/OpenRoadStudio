import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import orpty from 'liborpty.so';
import { ensureTermAssets, termBinRoot } from './TermAssets';
import { sandboxHome, exists, makeDir, joinPath, writeFile } from './LocalFs';
import {
  orfsPdkRoot, orfsRuntimeRoot, ensureRuntime, ensurePdks
} from './OrfsAssets';
import { quoteArg } from './ShellExec';
import { ProjectInfo, projectPdkDir, validateProject, generateDesignConfig } from './ProjectService';

const TAG: string = 'ORStudio';
const STAGES: string[] = ['synth', 'floorplan', 'place', 'cts', 'route', 'finish'];
const DECODER: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
const MAX_OUTPUT: number = 262144;

export class StageInfo {
  name: string = '';
  status: string = 'idle'; // idle | running | done | failed | stopped
  code: number = 0;
  seconds: number = 0;
  logPath: string = '';
}

export class FlowState {
  running: boolean = false;
  cancelled: boolean = false;
  message: string = '';
  logTail: string = '';
  output: string = '';
  projectRoot: string = '';
  stages: StageInfo[] = [];
  startedAt: number = 0;
  endedAt: number = 0;
}

function readLogTail(path: string, maxBytes: number = 6000): string {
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

function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve: (v: void) => void) => {
    setTimeout(() => {
      resolve();
    }, ms);
  });
}

export class FlowRunner {
  private static shared: FlowRunner | undefined = undefined;
  state: FlowState = new FlowState();
  private listeners: ((s: FlowState) => void)[] = [];
  private handle: number = -1;
  private currentStage: string = '';
  private stopRequested: boolean = false;
  private stopAt: number = 0;
  private outputBuf: string = '';
  private readLogPath: string = '';
  private readOffset: number = 0;

  static instance(): FlowRunner {
    if (FlowRunner.shared === undefined) {
      FlowRunner.shared = new FlowRunner();
    }
    return FlowRunner.shared;
  }

  subscribe(cb: (s: FlowState) => void): void {
    this.listeners.push(cb);
  }

  unsubscribe(cb: (s: FlowState) => void): void {
    const next: ((s: FlowState) => void)[] = [];
    for (const l of this.listeners) {
      if (l !== cb) {
        next.push(l);
      }
    }
    this.listeners = next;
  }

  private emit(): void {
    for (const l of this.listeners) {
      l(this.state);
    }
  }

  private appendOutput(text: string): void {
    if (text.length === 0) {
      return;
    }
    this.outputBuf += text;
    if (this.outputBuf.length > MAX_OUTPUT) {
      this.outputBuf = this.outputBuf.substring(this.outputBuf.length - MAX_OUTPUT);
    }
    this.state.output = this.outputBuf;
  }

  clearOutput(): void {
    this.outputBuf = '';
    this.state.output = '';
    this.emit();
  }

  private resetStageLog(stage: string, logPath: string): void {
    this.readLogPath = logPath;
    this.readOffset = 0;
    this.appendOutput('\n── ' + stage + ' (' + logPath + ') ──\n');
  }

  private pollLogDelta(logPath: string): void {
    try {
      const st: fileIo.Stat = fileIo.statSync(logPath);
      const size: number = Number(st.size);
      if (this.readLogPath !== logPath) {
        this.readLogPath = logPath;
        this.readOffset = 0;
      }
      if (size < this.readOffset) {
        this.readOffset = 0;
      }
      if (size <= this.readOffset) {
        return;
      }
      let want: number = size - this.readOffset;
      if (want > 131072) {
        want = 131072;
      }
      const f: fileIo.File = fileIo.openSync(logPath, fileIo.OpenMode.READ_ONLY);
      try {
        const buf: ArrayBuffer = new ArrayBuffer(want);
        const n: number = fileIo.readSync(f.fd, buf, { offset: this.readOffset, length: want });
        if (n > 0) {
          this.readOffset += n;
          this.appendOutput(DECODER.decodeToString(new Uint8Array(buf, 0, n)));
        }
      } finally {
        fileIo.closeSync(f);
      }
    } catch (e) {
      // log may not exist yet
    }
  }

  private initStages(): void {
    const arr: StageInfo[] = [];
    for (const name of STAGES) {
      const st: StageInfo = new StageInfo();
      st.name = name;
      arr.push(st);
    }
    this.state.stages = arr;
  }

  isRunning(): boolean {
    return this.state.running;
  }

  stop(): void {
    if (!this.state.running) {
      return;
    }
    this.stopRequested = true;
    this.stopAt = Date.now();
    this.state.cancelled = true;
    this.state.message = 'Stopping...';
    this.emit();
    if (this.handle >= 0) {
      try {
        const ctrl: ArrayBuffer = new ArrayBuffer(1);
        new Uint8Array(ctrl)[0] = 3;
        orpty.write(this.handle, ctrl);
      } catch (e) {
        // ignore
      }
      try {
        const handle: number = this.handle;
        setTimeout(() => {
          if (this.handle === handle && handle >= 0) {
            try {
              orpty.close(handle);
            } catch (e) {
              // ignore
            }
            this.handle = -1;
          }
        }, 1200);
      } catch (e) {
        // ignore
      }
    }
  }

  private envPrefix(p: ProjectInfo, logDir: string): string {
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
      + '; export QT_QPA_PLATFORM=offscreen'
      + '; export QT_PLUGIN_PATH=' + quoteArg(rt + '/plugins')
      + '; export QT_QPA_PLATFORM_PLUGIN_PATH=' + quoteArg(rt + '/plugins/platforms')
      + '; export QT_QPA_FONTDIR=/system/fonts'
      + '; export NUM_CORES=4'
      + '; export ORFS_BASH=' + quoteArg(rt + '/bin/bash');
  }

  private makeCommand(p: ProjectInfo, designConfig: string, stage: string, logPath: string): string {
    const rt: string = orfsRuntimeRoot();
    const pdkHome: string = orfsPdkRoot();
    const pre: string = this.envPrefix(p, joinPath(p.root, 'build/logs'));
    const makeArgs: string[] = [];
    makeArgs.push('--file=' + quoteArg(rt + '/flow/Makefile'));
    makeArgs.push('DESIGN_CONFIG=' + quoteArg(designConfig));
    makeArgs.push('WORK_HOME=' + quoteArg(joinPath(p.root, 'build')));
    makeArgs.push('FLOW_HOME=' + quoteArg(rt + '/flow'));
    makeArgs.push('PLATFORM_HOME=' + quoteArg(pdkHome));
    makeArgs.push('DESIGN_HOME=' + quoteArg(p.root));
    makeArgs.push('SHELL=' + quoteArg(rt + '/bin/bash'));
    makeArgs.push('OPENROAD_EXE=' + quoteArg(rt + '/bin/openroad'));
    makeArgs.push('OPENSTA_EXE=' + quoteArg(rt + '/bin/sta'));
    makeArgs.push('YOSYS_EXE=' + quoteArg(rt + '/bin/yosys'));
    makeArgs.push('PYTHON_EXE=' + quoteArg(rt + '/bin/python3'));
    makeArgs.push('NUM_CORES=4');
    return pre + '; cd ' + quoteArg(p.root) + ' && ' + quoteArg(rt + '/bin/make')
      + ' ' + makeArgs.join(' ') + ' ' + stage + ' > ' + quoteArg(logPath) + ' 2>&1';
  }

  private runStageCommand(p: ProjectInfo, designConfig: string, stage: string,
                          logPath: string): Promise<number> {
    return new Promise<number>((resolve: (code: number) => void) => {
      (async () => {
        try {
          const termRoot: string = await ensureTermAssets();
          const home: string | undefined = AppStorage.get<string>('shellHome');
          const homeDir: string = home !== undefined && home.length > 0 ? home : sandboxHome();
          const handle: number = orpty.open(120, 40, p.root, homeDir, 0, termRoot);
          if (handle < 0) {
            resolve(127);
            return;
          }
          this.handle = handle;
          const command: string = this.makeCommand(p, designConfig, stage, logPath)
            + '; echo __ORFS_FLOW_DONE__$?\n';
          let outBuf: string = '';
          let sent: boolean = false;
          let done: boolean = false;
          const marker: string = '__ORFS_FLOW_DONE__';
          const startMs: number = Date.now();
          let lastTailMs: number = 0;
          const timer: number = setInterval(() => {
            if (done) {
              return;
            }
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
            let rounds: number = 0;
            while (chunk !== null && chunk.byteLength > 0 && rounds < 16) {
              rounds += 1;
              outBuf += decodeAscii(new Uint8Array(chunk));
              if (outBuf.length > 65536) {
                outBuf = outBuf.substring(outBuf.length - 32768);
              }
              chunk = orpty.read(handle);
            }
            if (sent) {
              let pos: number = outBuf.indexOf(marker);
              let code: number = -1;
              let matched: boolean = false;
              while (pos >= 0) {
                const after: string = outBuf.substring(pos + marker.length);
                const m: RegExpMatchArray | null = after.match(/^(\d+)/);
                if (m !== null) {
                  code = Number.parseInt(m[1], 10);
                  matched = true;
                  break;
                }
                pos = outBuf.indexOf(marker, pos + 1);
              }
              if (matched) {
                done = true;
                clearInterval(timer);
                this.handle = -1;
                try {
                  orpty.close(handle);
                } catch (e) {
                  // ignore
                }
                resolve(code);
                return;
              }
              const ex: number = orpty.exited(handle);
              if (ex >= 0) {
                done = true;
                clearInterval(timer);
                this.handle = -1;
                try {
                  orpty.close(handle);
                } catch (e) {
                  // ignore
                }
                resolve(ex);
                return;
              }
            }
            if (this.stopRequested && this.stopAt > 0
              && Date.now() - this.stopAt > 1500) {
              done = true;
              clearInterval(timer);
              this.handle = -1;
              try {
                orpty.close(handle);
              } catch (e) {
                // ignore
              }
              resolve(130);
              return;
            }
            const now: number = Date.now();
            if (now - lastTailMs >= 250) {
              lastTailMs = now;
              this.pollLogDelta(logPath);
              this.state.logTail = readLogTail(logPath);
              this.state.output = this.outputBuf;
              this.emit();
            }
          }, 150);
        } catch (e) {
          hilog.error(0x0000, TAG, 'flow run stage failed');
          resolve(127);
        }
      })();
    });
  }

  async start(p: ProjectInfo, stages: string[] = []): Promise<void> {
    if (this.state.running) {
      return;
    }
    const err: string = validateProject(p);
    if (err.length > 0) {
      this.state = new FlowState();
      this.state.message = err;
      this.initStages();
      this.emit();
      return;
    }
    const rtOk: boolean = await ensureRuntime();
    if (!rtOk) {
      this.state = new FlowState();
      this.state.message = 'ORFS runtime is not prepared.';
      this.initStages();
      this.emit();
      return;
    }
    if (p.platformSource === 'builtin') {
      const pdkOk: boolean = await ensurePdks();
      if (!pdkOk) {
        this.state = new FlowState();
        this.state.message = 'PDK pack is not prepared.';
        this.initStages();
        this.emit();
        return;
      }
    }
    const state: FlowState = new FlowState();
    state.projectRoot = p.root;
    state.running = true;
    state.startedAt = Date.now();
    state.message = 'Preparing...';
    this.state = state;
    this.stopRequested = false;
    this.stopAt = 0;
    this.outputBuf = '';
    this.readLogPath = '';
    this.readOffset = 0;
    this.appendOutput('── OpenROAD Flow: ' + p.name + ' / '
      + (stages.length > 0 ? stages.join(', ') : 'all stages') + ' ──\n');
    this.initStages();
    this.emit();

    const logsDir: string = joinPath(p.root, 'build/logs/flow');
    try {
      makeDir(joinPath(p.root, 'build/tmp'));
      makeDir(logsDir);
    } catch (e) {
      state.running = false;
      state.message = 'Cannot create build directory: ' + e.toString();
      this.emit();
      return;
    }
    let designConfig: string = '';
    try {
      designConfig = generateDesignConfig(p);
    } catch (e) {
      state.running = false;
      state.message = 'Cannot write design config: ' + e.toString();
      this.emit();
      return;
    }
    const runList: string[] = stages.length > 0 ? stages : STAGES;
    let failed: boolean = false;
    for (const st of state.stages) {
      if (runList.indexOf(st.name) < 0) {
        st.status = 'idle';
      } else {
        st.status = 'pending';
      }
    }
    this.emit();
    for (const name of runList) {
      if (this.stopRequested) {
        break;
      }
      let stInfo: StageInfo | undefined = undefined;
      for (const s of state.stages) {
        if (s.name === name) {
          stInfo = s;
        }
      }
      if (stInfo === undefined) {
        continue;
      }
      const logPath: string = joinPath(logsDir, name + '.log');
      stInfo.logPath = logPath;
      stInfo.status = 'running';
      stInfo.code = 0;
      this.currentStage = name;
      state.message = 'Running ' + name + '...';
      state.logTail = '';
      this.resetStageLog(name, logPath);
      this.emit();
      const t0: number = Date.now();
      const code: number = await this.runStageCommand(p, designConfig, name, logPath);
      stInfo.seconds = Math.round((Date.now() - t0) / 1000);
      stInfo.code = code;
      this.pollLogDelta(logPath);
      state.logTail = readLogTail(logPath);
      state.output = this.outputBuf;
      if (this.stopRequested) {
        stInfo.status = 'stopped';
        state.message = 'Stopped at ' + name;
        break;
      }
      if (code === 0) {
        stInfo.status = 'done';
      } else {
        stInfo.status = 'failed';
        state.message = name + ' failed (exit ' + code.toString() + ')';
        failed = true;
        this.emit();
        break;
      }
      this.emit();
    }
    state.running = false;
    state.endedAt = Date.now();
    if (!failed && !this.stopRequested) {
      state.message = 'Flow finished';
    }
    this.currentStage = '';
    this.emit();
  }
}

#!/usr/bin/env python3
"""Collect the ORFS runtime, PDK packs, example project and offline help.

Default builds every public flow/platforms PDK.  Use --pdks core (sky130hd,
nangate45) or --pdks list for a smaller bundle.  Output is chunked tar.gz
archives plus a simple line manifest under rawfile/orfs so the HAP stays
self-contained and the app can stream the archive chunks into filesDir.
"""
import argparse
import gzip
import html
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile

HERE = os.path.dirname(os.path.abspath(__file__))
STUDIO_ROOT = os.path.dirname(HERE)
ROOT = os.environ.get('ORFS_ROOT') or os.path.abspath(
    os.path.join(HERE, '..', '..', 'OpenROAD-flow-scripts'))
HB = '/storage/Users/currentUser/.harmonybrew'
HOME = '/storage/Users/currentUser'
ORFS_DEPS = os.path.join(HOME, 'orfs-deps')
STAGE = '/data/storage/el2/base/temp/deveco/orfs-stage'
OUT = os.environ.get('ORFS_OUT') or os.path.join(
    STUDIO_ROOT, 'OpenRoadViewer', 'entry', 'src', 'main', 'resources', 'rawfile', 'orfs')
CHUNK_SIZE = 12 * 1024 * 1024
VERSION = 'orfs-2026-12-29-v6'
EXTRA_BINARIES = ['column']
EXAMPLE_MAKEFILE = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                'example-Makefile.mk')
READELF = os.path.join(HB, 'bin/readelf')
SKIP_LIBS = {'libc.so', 'ld-musl-aarch64.so.1', 'libc.musl-aarch64.so.1'}
SHEBANG_PLACEHOLDER_BASH = '#!/bin/sh\n'


def log(msg):
    print('[orfs-assets]', msg, flush=True)


def mkdir(p):
    os.makedirs(p, exist_ok=True)


def copy_file(src, dst, mode=None):
    mkdir(os.path.dirname(dst))
    if os.path.exists(dst):
        return
    shutil.copy2(os.path.realpath(src), dst)
    if mode is not None:
        os.chmod(dst, mode)


def copy_tree(src, dst, ignore=None):
    if not os.path.isdir(src):
        return
    mkdir(os.path.dirname(dst))
    if os.path.exists(dst):
        shutil.rmtree(dst)
    shutil.copytree(src, dst, ignore=ignore, symlinks=False)


def run_readelf(path):
    try:
        out = subprocess.check_output([READELF, '-d', path], text=True,
                                      stderr=subprocess.DEVNULL)
    except Exception:
        return [], []
    needed = []
    runpaths = []
    m = re.search(r'\(RUNPATH\)\s+Library runpath: \[(.*?)\]', out)
    if m:
        runpaths = [x for x in m.group(1).split(':') if x]
    m = re.search(r'\(RPATH\)\s+Library rpath: \[(.*?)\]', out)
    if m:
        runpaths += [x for x in m.group(1).split(':') if x]
    for line in out.splitlines():
        m = re.search(r'\(NEEDED\)\s+Shared library: \[(.*?)\]', line)
        if m:
            needed.append(m.group(1))
    return needed, runpaths


_lib_index = None


def build_lib_index():
    global _lib_index
    if _lib_index is not None:
        return _lib_index
    dirs = [os.path.join(HB, 'lib')]
    opt = os.path.join(HB, 'opt')
    if os.path.isdir(opt):
        for name in os.listdir(opt):
            d = os.path.join(opt, name, 'lib')
            if os.path.isdir(d):
                dirs.append(d)
    for d in [os.path.join(ORFS_DEPS, 'lib'), os.path.join(ORFS_DEPS, 'qt5/lib')]:
        if os.path.isdir(d):
            dirs.append(d)
    sdklib = os.path.join(HB, 'Cellar/ohos-sdk-native/26.0.0.38/llvm/lib/aarch64-linux-ohos')
    if os.path.isdir(sdklib):
        dirs.append(sdklib)
    # Bundled numpy/pandas libraries and the system libraries that the
    # toybox/sh binaries in runtime/bin are linked against.
    for extra in [
        os.path.join(HOME, '.local/lib/python3.15/site-packages/numpy.libs'),
        os.path.join(HOME, '.local/lib/python3.15/site-packages/pandas.libs'),
    ]:
        if os.path.isdir(extra):
            dirs.append(extra)
    index = {}
    for d in dirs:
        try:
            names = os.listdir(d)
        except Exception:
            continue
        for n in names:
            if '.so' not in n:
                continue
            p = os.path.join(d, n)
            if os.path.isfile(p):
                index.setdefault(n, p)
    _lib_index = index
    return index


def find_lib(name, extra_dirs=None):
    if name in SKIP_LIBS:
        return None
    if extra_dirs:
        for d in extra_dirs:
            if d.startswith('/') and os.path.isfile(os.path.join(d, name)):
                return os.path.join(d, name)
    idx = build_lib_index()
    if name in idx:
        return idx[name]
    if os.path.isfile(name):
        return name
    return None


def collect_deps(paths, lib_dir, required=True, skip_prefixes=None):
    copied = set()
    queued_paths = set()
    queue = list(paths)
    unresolved = set()
    skip_prefixes = skip_prefixes or []
    while queue:
        path = queue.pop(0)
        if not os.path.isfile(path) or path in queued_paths:
            continue
        queued_paths.add(path)
        needed, runpaths = run_readelf(path)
        # also try the library's own dir
        own = [os.path.dirname(path)] + runpaths
        for n in needed:
            if n in copied or n in SKIP_LIBS:
                continue
            src = find_lib(n, own)
            if src is None:
                unresolved.add(n)
                continue
            if any(src.startswith(pref) for pref in skip_prefixes):
                # already copied as part of python site-packages / stdlib
                copied.add(n)
                queue.append(src)
                continue
            dst = os.path.join(lib_dir, n)
            copy_file(src, dst)
            copied.add(n)
            queue.append(dst)
    if unresolved:
        msg = 'unresolved: ' + ', '.join(sorted(unresolved))
        if required:
            log('WARN ' + msg)
        else:
            log('warn ' + msg)
    return copied


def prep_runtime(stage):
    rt = os.path.join(stage, 'runtime')
    bin_dir = os.path.join(rt, 'bin')
    lib_dir = os.path.join(rt, 'lib')
    mkdir(bin_dir)
    mkdir(lib_dir)

    # Binaries that drive the flow.
    tools = [
        (os.path.join(ROOT, 'tools/install/OpenROAD/bin/openroad'), 'openroad', 0o755),
        (os.path.join(ROOT, 'tools/install/OpenROAD/bin/sta'), 'sta', 0o755),
        (os.path.join(ROOT, 'tools/install/yosys/bin/yosys'), 'yosys', 0o755),
        (os.path.join(ROOT, 'tools/install/yosys/bin/yosys-abc'), 'yosys-abc', 0o755),
        (os.path.join(HB, 'bin/bash'), 'bash', 0o755),
        (os.path.join(HB, 'bin/make'), 'make', 0o755),
        (os.path.join(HB, 'opt/python@3.15/bin/python3.15'), 'python3', 0o755),
        ]
    bins = []
    for src, name, mode in tools:
        if not os.path.isfile(src):
            raise SystemExit('required runtime binary not found: ' + src)
        dst = os.path.join(bin_dir, name)
        copy_file(src, dst, mode)
        bins.append(dst)
    for name in EXTRA_BINARIES:
        src = os.path.join(HB, 'bin', name)
        if os.path.isfile(src):
            dst = os.path.join(bin_dir, name)
            copy_file(src, dst, 0o755)
            bins.append(dst)
        else:
            log('WARN optional tool not found: ' + src)


    # Python stdlib (trimmed) + required site-packages.
    py_std = os.path.join(HB, 'Cellar/python@3.15/3.15.2_4/lib/python3.15')
    py_dst = os.path.join(rt, 'python/lib/python3.15')
    if os.path.isdir(py_std):
        skip_top = {'test', 'idlelib', 'tkinter', 'turtledemo', 'ensurepip',
                    'pydoc_data', 'site-packages', 'config-3.15-aarch64-linux-musl'}

        def py_ignore(dirpath, names):
            rel = os.path.relpath(dirpath, py_std)
            out = set()
            if rel == '.':
                out = skip_top.intersection(names)
            if '__pycache__' in names:
                out.add('__pycache__')
            return out
        # copytree dst must not exist
        if os.path.exists(py_dst):
            shutil.rmtree(py_dst)
        shutil.copytree(py_std, py_dst, ignore=py_ignore, symlinks=False)

    site = os.path.join(py_dst, 'site-packages')
    mkdir(site)
    local_site = os.path.join(HOME, '.local/lib/python3.15/site-packages')
    hb_site = os.path.join(HB, 'lib/python3.15/site-packages')
    pkg_candidates = [
        (os.path.join(local_site, 'yaml'), 'yaml'),
        (os.path.join(hb_site, 'klayout'), 'klayout'),
        (os.path.join(hb_site, 'pya'), 'pya'),
        (os.path.join(local_site, 'numpy'), 'numpy'),
        (os.path.join(local_site, 'numpy.libs'), 'numpy.libs'),
        (os.path.join(local_site, 'pandas'), 'pandas'),
        (os.path.join(local_site, 'pandas.libs'), 'pandas.libs'),
        (os.path.join(local_site, 'dateutil'), 'dateutil'),
        (os.path.join(local_site, 'tzdata'), 'tzdata'),
        (os.path.join(local_site, 'ruyaml'), 'ruyaml'),
    ]
    for src, name in pkg_candidates:
        if os.path.isdir(src):
            dst = os.path.join(site, name)
            if os.path.exists(dst):
                shutil.rmtree(dst)
            shutil.copytree(src, dst, ignore=lambda d, n: {
                '__pycache__', '_yaml.cpython-315-aarch64-linux-musl.so'
            }.intersection(n), symlinks=False)

    # Qt platform plugins for headless OpenROAD (offscreen/minimal) and image IO.
    qt_plugins = os.path.join(ORFS_DEPS, 'qt5/plugins')
    for sub in ['platforms', 'imageformats']:
        srcp = os.path.join(qt_plugins, sub)
        if os.path.isdir(srcp):
            copy_tree(srcp, os.path.join(rt, 'plugins', sub))

    # Collect shared libraries for binaries, python stdlib extensions and klayout.
    all_so = list(bins)
    for r, d, files in os.walk(os.path.join(rt, 'plugins')):
        for f in files:
            if f.endswith('.so'):
                all_so.append(os.path.join(r, f))
    for base in [os.path.join(py_dst, 'lib-dynload'), site]:
        if os.path.isdir(base):
            for r, d, files in os.walk(base):
                for f in files:
                    if f.endswith('.so'):
                        all_so.append(os.path.join(r, f))
    skip_pref = [os.path.realpath(os.path.join(hb_site, 'klayout')),
                 os.path.realpath(os.path.join(hb_site, 'pya')),
                 os.path.realpath(os.path.join(local_site, 'yaml')),
                 os.path.realpath(os.path.join(py_dst, '')),
                 os.path.realpath(site)]
    collect_deps(all_so, lib_dir, required=True, skip_prefixes=skip_pref)

    # ORFS flow scripts (not designs; PDKs live in the PDK archive).
    flow_src = os.path.join(ROOT, 'flow')
    flow_dst = os.path.join(rt, 'flow')
    mkdir(flow_dst)
    copy_file(os.path.join(flow_src, 'Makefile'), os.path.join(flow_dst, 'Makefile'))
    copy_tree(os.path.join(flow_src, 'scripts'), os.path.join(flow_dst, 'scripts'),
              ignore=lambda d, n: {'__pycache__'}.intersection(n))
    copy_tree(os.path.join(flow_src, 'util'), os.path.join(flow_dst, 'util'),
              ignore=lambda d, n: {'__pycache__'}.intersection(n))
    copy_tree(os.path.join(flow_src, 'platforms/common'),
              os.path.join(flow_dst, 'platforms/common'))

    # Tool data directories (Yosys techmap/simlib, OpenROAD GUI resources).
    yshare = os.path.join(ROOT, 'tools/install/yosys/share/yosys')
    if os.path.isdir(yshare):
        copy_tree(yshare, os.path.join(rt, 'share/yosys'))
    oshare = os.path.join(ROOT, 'tools/install/OpenROAD/share/openroad')
    if os.path.isdir(oshare):
        copy_tree(oshare, os.path.join(rt, 'share/openroad'))

    # Small runtime README/metadata.
    with open(os.path.join(rt, 'RUNTIME'), 'w') as f:
        f.write(VERSION + '\n')
    return rt


def prep_pdks(stage, selection):
    pd = os.path.join(stage, 'pdks')
    mkdir(pd)
    src_home = os.path.join(ROOT, 'flow/platforms')
    avail = [n for n in os.listdir(src_home)
             if os.path.isdir(os.path.join(src_home, n)) and n != 'common']
    if selection == 'all':
        names = sorted(avail)
    elif selection == 'core':
        names = [n for n in ['sky130hd', 'nangate45'] if n in avail]
    else:
        names = [n.strip() for n in selection.split(',') if n.strip() in avail]
    log('PDKs: ' + ', '.join(names))
    for n in names:
        copy_tree(os.path.join(src_home, n), os.path.join(pd, n))
    return pd, names


def prep_example(stage):
    ex = os.path.join(stage, 'example')
    proj = os.path.join(ex, 'sky130hd-gcd')
    mkdir(os.path.join(proj, 'rtl'))
    shutil.copy2(os.path.join(ROOT, 'flow/designs/src/gcd/gcd.v'),
                 os.path.join(proj, 'rtl/gcd.v'))
    shutil.copy2(os.path.join(ROOT, 'flow/designs/sky130hd/gcd/constraint.sdc'),
                 os.path.join(proj, 'constraint.sdc'))
    with open(os.path.join(proj, 'config.mk'), 'w') as f:
        f.write('''# OpenROAD Studio example design configuration (ORFS-compatible).
export DESIGN_NAME = gcd
export PLATFORM    = sky130hd

export VERILOG_FILES = $(PROJECT_DIR)/rtl/gcd.v
export SDC_FILE      = $(PROJECT_DIR)/constraint.sdc

export ADDER_MAP_FILE :=
export CORE_UTILIZATION = 38
export TNS_END_PERCENT = 100
export SETUP_REPAIR_PHASES = PARALLEL_EVAL
export SWAP_ARITH_OPERATORS = 1
export OPENROAD_HIERARCHICAL = 1
''')
    with open(os.path.join(proj, 'project.json'), 'w') as f:
        json.dump({
            'schemaVersion': 1,
            'name': 'sky130hd-gcd',
            'designName': 'gcd',
            'createdFrom': 'template:sky130hd-gcd',
            'platform': {'name': 'sky130hd', 'source': 'builtin'},
            'rtl': [{'source': 'project', 'path': 'rtl/gcd.v'}],
            'configPath': 'config.mk',
            'flowVariant': 'base'
        }, f, indent=2)
    with open(os.path.join(proj, '.gitignore'), 'w') as f:
        f.write('build/\n*.log\n')
    with open(os.path.join(proj, 'README.md'), 'w') as f:
        f.write('''# sky130hd/gcd example

This project is the packaged OpenROAD-flow-scripts RTL-to-GDS example.

* `rtl/gcd.v` – RTL top module `gcd`
* `constraint.sdc` – timing constraints
* `config.mk` – ORFS design configuration
* `project.json` – OpenRoad Studio project metadata
* `Makefile` – run stages or the whole flow, optionally opening the GUI
* `build/` – generated logs, results and reports (`6_final.gds` under `build/results/sky130hd/gcd/base/`)

Run the flow from the Flow panel, or from a terminal in this folder:

    make all            # all stages, headless
    make all GUI=1      # all stages, then open final result in the GUI
    make synth GUI=1    # one stage (synth/floorplan/place/cts/route/finish)
''')
    shutil.copy2(EXAMPLE_MAKEFILE, os.path.join(proj, 'Makefile'))

    ibex = os.path.join(ex, 'sky130hd-ibex')
    mkdir(os.path.join(ibex, 'rtl'))
    shutil.copytree(os.path.join(ROOT, 'flow/designs/src/ibex_sv'),
                    os.path.join(ibex, 'rtl'),
                    dirs_exist_ok=True)
    shutil.copy2(os.path.join(ROOT, 'flow/designs/sky130hd/ibex/constraint.sdc'),
                 os.path.join(ibex, 'constraint.sdc'))
    shutil.copy2(os.path.join(ROOT, 'flow/designs/sky130hd/ibex/fastroute.tcl'),
                 os.path.join(ibex, 'fastroute.tcl'))
    with open(os.path.join(ibex, 'config.mk'), 'w') as f:
        f.write('''# OpenROAD Studio complex example design configuration (ORFS-compatible).
export DESIGN_NICKNAME = ibex
export DESIGN_NAME = ibex_core
export PLATFORM    = sky130hd

export VERILOG_FILES = $(sort $(wildcard $(PROJECT_DIR)/rtl/*.sv)) \\
    $(PROJECT_DIR)/rtl/syn/rtl/prim_clock_gating.v
export VERILOG_INCLUDE_DIRS = \\
    $(PROJECT_DIR)/rtl/vendor/lowrisc_ip/prim/rtl/
export SYNTH_HDL_FRONTEND = slang
export SDC_FILE      = $(PROJECT_DIR)/constraint.sdc

export ADDER_MAP_FILE :=
export CORE_UTILIZATION = 50
export PLACE_DENSITY_LB_ADDON = 0.25
export TNS_END_PERCENT = 100
export SETUP_REPAIR_PHASES = PARALLEL_EVAL
export FASTROUTE_TCL = $(PROJECT_DIR)/fastroute.tcl
export CTS_CLUSTER_SIZE = 20
export CTS_CLUSTER_DIAMETER = 50
export SWAP_ARITH_OPERATORS = 1
export OPENROAD_HIERARCHICAL = 1
''')
    with open(os.path.join(ibex, 'project.json'), 'w') as f:
        json.dump({
            'schemaVersion': 1,
            'name': 'sky130hd-ibex',
            'designName': 'ibex_core',
            'createdFrom': 'template:sky130hd-ibex',
            'platform': {'name': 'sky130hd', 'source': 'builtin'},
            'rtl': [{'source': 'project', 'path': 'rtl'}],
            'configPath': 'config.mk',
            'flowVariant': 'base'
        }, f, indent=2)
    with open(os.path.join(ibex, '.gitignore'), 'w') as f:
        f.write('build/\n*.log\n')
    with open(os.path.join(ibex, 'README.md'), 'w') as f:
        f.write('''# sky130hd/ibex example (complex)

This project is the packaged OpenROAD-flow-scripts complex example: the
lowRISC Ibex RV32IMC/EMC two-stage RISC-V core (ibex_core) on sky130hd.

* `rtl/` - ibex_sv SystemVerilog sources (including vendor prim headers and prim_clock_gating)
* `constraint.sdc` - 8.0 ns clock constraint
* `fastroute.tcl` - routing layer adjustments
* `config.mk` - ORFS design configuration (uses the slang synthesis frontend)
* `project.json` - OpenRoad Studio project metadata
* `Makefile` - run stages or the whole flow, optionally opening the GUI
* `build/` - generated logs, results and reports (`6_final.gds` under `build/results/sky130hd/ibex_core/base/`)

Run the flow from the Flow panel; ibex is much larger than gcd so expect a
longer runtime. Use Run All or run stages one by one. From a terminal in this
folder: `make all`, `make all GUI=1`, or `make synth GUI=1` etc.
''')
    shutil.copy2(EXAMPLE_MAKEFILE, os.path.join(ibex, 'Makefile'))
    return ex


def md_html(md):
    try:
        sys.path.insert(0, os.path.join(HOME, '.local/lib/python3.15/site-packages'))
        from markdown_it import MarkdownIt
        return MarkdownIt('commonmark', {'html': True, 'linkify': False}).enable('table').render(md)
    except Exception:
        return '<pre>' + html.escape(md) + '</pre>'


def rewrite_links(body, out_path, src_root, out_root):
    # rewrite relative .md links to .html within the generated help tree
    def repl(m):
        href = m.group(1)
        if href.startswith(('http://', 'https://', '#', 'mailto:')):
            return m.group(0)
        page, _, frag = href.partition('#')
        newpage = page[:-3] + '.html' if page.endswith('.md') else page
        if page.startswith('/'):
            rel = page.lstrip('/')
            return 'href="' + rel[:-3] + '.html' + ('#' + frag if frag else '') + '"'
        # relative to current output directory
        cur = os.path.dirname(out_path)
        target = os.path.normpath(os.path.join(cur, newpage))
        try:
            rel = os.path.relpath(target, cur)
        except Exception:
            rel = newpage
        return 'href="' + rel + ('#' + frag if frag else '') + '"'
    return re.sub(r'href="([^"]+)"', repl, body)


HTML_HEAD = '''<!doctype html><html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<style>
body{background:#1e1e1e;color:#d4d4d4;font:14px/1.65 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;margin:0;padding:24px 34px;max-width:1100px}
h1,h2,h3,h4{color:#fff;border-bottom:1px solid #333;padding-bottom:4px}
a{color:#4fc1ff;text-decoration:none}a:hover{text-decoration:underline}
code,pre{font-family:"DejaVu Sans Mono",monospace;background:#2b2b2b;color:#e8e8e8}
code{padding:1px 4px;border-radius:3px}pre{padding:12px 14px;overflow:auto;border-radius:5px}
table{border-collapse:collapse}th,td{border:1px solid #444;padding:4px 8px}
blockquote{border-left:3px solid #555;margin-left:0;padding-left:12px;color:#aaa}
</style></head><body>'''


def write_html(path, title, body):
    mkdir(os.path.dirname(path))
    with open(path, 'w') as f:
        f.write(HTML_HEAD + '<h1>' + html.escape(title) + '</h1>' + body + '</body></html>')


def rst_html(rst):
    # Small dependency-free RST reader: headings, literal/code blocks, inline code.
    lines = rst.splitlines()
    out = []
    i = 0
    para = []

    def flush():
        if para:
            text = ' '.join(x.strip() for x in para).strip()
            if text:
                out.append('<p>' + html.escape(text) + '</p>')
            para.clear()

    while i < len(lines):
        line = lines[i]
        nxt = lines[i + 1] if i + 1 < len(lines) else ''
        if line.strip() and nxt and len(nxt.strip()) >= 3 and set(nxt.strip()) <= set('=-~^"#*+'):
            flush()
            ch = nxt.strip()[0]
            level = {'=': 1, '-': 2, '~': 3, '^': 4}.get(ch, 3)
            out.append('<h%d>%s</h%d>' % (level, html.escape(line.strip()), level))
            i += 2
            continue
        if line.lstrip().startswith('.. code-block::') or line.lstrip().startswith('.. literalinclude::'):
            flush()
            i += 1
            while i < len(lines) and (not lines[i].strip() or lines[i].startswith('   ') or lines[i].startswith('\t')):
                i += 1
            while i < len(lines) and (lines[i].startswith('   ') or lines[i].startswith('\t') or not lines[i].strip()):
                # stop if next non-empty unindented line
                if lines[i].strip() and not (lines[i].startswith('   ') or lines[i].startswith('\t')):
                    break
                i += 1
            # collect indented block
            j = i
            block = []
            while j < len(lines) and (not lines[j].strip() or lines[j].startswith('   ') or lines[j].startswith('\t')):
                if lines[j].strip() and not (lines[j].startswith('   ') or lines[j].startswith('\t')):
                    break
                block.append(lines[j])
                j += 1
            if any(x.strip() for x in block):
                out.append('<pre>' + html.escape('\n'.join(x[3:] if x.startswith('   ') else x for x in block).strip('\n')) + '</pre>')
            i = j
            continue
        if line.lstrip().startswith('.. '):
            flush()
            i += 1
            continue
        if line.strip() == '' :
            flush()
        elif line.startswith('   ') or line.startswith('\t'):
            flush()
            block = [line]
            i += 1
            while i < len(lines) and (lines[i].startswith('   ') or lines[i].startswith('\t') or not lines[i].strip()):
                block.append(lines[i]); i += 1
            out.append('<pre>' + html.escape('\n'.join(x[3:] if x.startswith('   ') else x for x in block).strip('\n')) + '</pre>')
            continue
        else:
            para.append(line)
        i += 1
    flush()
    body = '\n'.join(out)
    body = re.sub(r'``([^`]+)``', r'<code>\1</code>', body)
    body = re.sub(r':[a-z]+:`([^`]+)`', r'\1', body)
    return body


HELP_GUIDE = '''# 工程示例使用指导（OpenROAD Studio）

## 快速开始

1. 安装应用后首次打开 **Flow** 面板，应用会在后台解包内置的 ORFS 运行环境、PDK 与示例工程；进度完成后可运行流程。
2. 通过菜单栏 **Flow** 选择 `Open Example Project` 打开内置示例（`sky130hd/gcd` 或复杂示例 `sky130hd/ibex`），或选择 `New Project from Example` 从模板创建新工程。
3. 打开工程后点击 **Run All**，应用按 `synth → floorplan → place → cts → route → finish` 阶段执行 RTL → GDS 全流程。
4. 执行完成后，在 `build/results/<platform>/<design>/base/` 下查看 `6_final.gds`、`6_final.def`、`6_final.v` 等产物；日志位于 `build/logs/flow/`，报告位于 `build/reports/`。

## 内置 PDK 与版本

应用默认打包全部 ORFS 平台 PDK（固定为下列快照版本，离线可用）：

| Platform | 工艺 / PDK | 版本 / 快照 | 说明 |
| --- | --- | --- | --- |
| `sky130hd` | SkyWater SKY130 HD (130nm) | Open_PDKs 快照，`sky130_fd_sc_hd` | 高密度标准单元库；示例默认平台，TT 025C 1.80V |
| `sky130hs` | SkyWater SKY130 HS (130nm) | Open_PDKs 快照，`sky130_fd_sc_hs` | 高速度标准单元库 |
| `sky130io` | SkyWater SKY130 IO | Open_PDKs 快照 | IO Pad 单元（`sky130_dummy_io` 等） |
| `sky130ram` | SkyWater SKY130 SRAM | Open_PDKs 快照 SRAM 配置 | 1KB/2KB/4KB 单口/双口 SRAM 宏单元 |
| `nangate45` | Nangate Open Cell Library (45nm) | `PDKv1.3_v2010_12.Apache.CCL` | 免费开源标准单元库，适合研究/教学 |
| `asap7` | ASAP7 Predictive PDK (7nm) | `v1.7` | 含 FakeRAM 2.0 存储宏模型 |
| `gf180` | GlobalFoundries GF180MCU (180nm) | Open_PDKs `gf180mcu_fd_sc_mcu7t5v0` / `9t5v0` | 支持 9T/7T、5LM_1TM 等选项 |
| `ihp-sg13g2` | IHP SG13G2 (130nm BiCMOS) | IHP Open PDK 快照（标准单元库 2024-07 构建） | 含 CMOS + HBT/RF 器件 |
| `gt2n` | GT2N (2nm GAAFET + BSPDN) | 初始版本，commit `308b221` (2026-06-09) | 71 个标准单元，面向多宽度/VT 研究 |

> 上述版本随应用内置资产固定；如需使用其他版本 PDK，可在 **Flow** 菜单通过 `External PDK...` 引用或 `Import PDK...` 导入。

## 内置示例工程

### 1. sky130hd/gcd（入门示例）

`sky130hd/gcd` 是小型 RTL-to-GDS 入门示例，适合快速验证环境与查看结果：

- 顶层模块：`gcd`，RTL 位于 `rtl/gcd.v`。
- 约束：`constraint.sdc`；配置：`config.mk`。
- 默认平台：`sky130hd`；典型全流程约 1~2 分钟。
- 产物：`build/results/sky130hd/gcd/base/6_final.gds`。

### 2. sky130hd/ibex（复杂工程示例）

`sky130hd/ibex` 是复杂工程示例，以 lowRISC **Ibex** 32 位 RISC-V 内核（`RV32IMC/EMC`，两级流水线）为例，来源于 upstream commit `77d801001554cce8fe69e742e96539eecbe74425`：

- 顶层模块：`ibex_core`，SystemVerilog 源码位于 `rtl/`（含 `vendor/lowrisc_ip/prim/rtl` 头文件与 `syn/rtl/prim_clock_gating.v`）。
- 约束：`constraint.sdc`（8.0ns 时钟）；`fastroute.tcl` 配置布线层调整。
- 配置：`config.mk` 使用 `SYNTH_HDL_FRONTEND = slang`、`CORE_UTILIZATION = 50`、`CTS_CLUSTER_SIZE = 20`、`SWAP_ARITH_OPERATORS = 1`、`OPENROAD_HIERARCHICAL = 1` 等。
- 规模与耗时明显大于 `gcd`：建议单独运行各阶段观察进度（`synth → floorplan → place → cts → route → finish`），并预留足够运行时间与存储空间。
- 产物：`build/results/sky130hd/ibex_core/base/6_final.gds`。

两个示例均可在 **Flow → Open Example Project** 中打开；**Flow → New Project from Example** 可复制为独立工程（工程名如 `gcd-project` / `ibex-project`）后自由修改。

## 示例工程结构

```
sky130hd-gcd/
  Makefile          按阶段/全流程执行，GUI=1 可用 GUI 打开
  config.mk         ORFS design 配置
  constraint.sdc    SDC 时序约束
  rtl/gcd.v         顶层模块 gcd 的 RTL
  project.json      工程元数据（PDK/RTL/模板信息）
  build/            运行产物（logs/results/reports/objects/tmp）

sky130hd-ibex/
  Makefile          按阶段/全流程执行，GUI=1 可用 GUI 打开
  config.mk         ORFS design 配置（slang 前端）
  constraint.sdc    SDC 时序约束
  fastroute.tcl     全局布线层调整
  rtl/               ibex_sv SystemVerilog 源码（含 vendor 头文件）
  project.json      工程元数据
  build/            运行产物
```

## 运行与查看结果

- **Run All**：依次执行全部阶段；已完成的阶段由 Make 增量跳过。**Run**：仅执行勾选的阶段。
- **单阶段/勾选**：阶段前复选框选择要运行的阶段；阶段失败打红叉并查看对应日志。
- **停止/重跑**：运行中可 Stop；重新运行会复用已有结果或按需要重跑。
- **结果报告**：Flow 面板列出 `results/` 与 `reports/`；可在 GUI 单选开启后自动打开阶段 ODB 或最终 GDS。
- **终端方式**：在示例工程目录直接执行 `make all`（全流程）、`make synth|floorplan|place|cts|route|finish`（单阶段），追加 `GUI=1` 可在完成后用 GUI 打开（例如 `make all GUI=1`、`make synth GUI=1`）；`make gui` 等价于全流程后打开最终结果。Makefile 会自动定位运行时与 PDK 路径，也可用 `RUNTIME_ROOT=...`、`PDK_ROOT=...`、`DESIGN_CONFIG=...` 覆盖。

## 修改示例

- 修改 `rtl/` 中 RTL 后重新运行即可验证变更（ibex 修改 `ibex_core.sv` 等）。
- 修改 `constraint.sdc` 调整时钟周期、输入输出延迟等约束。
- 修改 `config.mk` 中的 `CORE_UTILIZATION`、`PLACE_DENSITY_LB_ADDON`、`TNS_END_PERCENT` 等流程变量。
- 每次运行前应用会根据 `project.json` 与 `config.mk` 生成 `build/generated/design-config.mk`，不要手改生成文件。

## 基于示例创建新工程

1. 在 **Flow → New Project from Example** 中选择 `sky130hd/gcd` 或 `sky130hd/ibex` 模板。
2. 应用复制模板到工程目录并生成新的 `project.json`、`config.mk`（如 `gcd-project` / `ibex-project`）。
3. 修改 `DESIGN_NAME` 时请确保 RTL 顶层模块名称一致。
4. 创建完成后自动打开新工程，可直接编辑 RTL/SDC/配置并运行。

## 外部 PDK 与 RTL

- **外部 PDK**：**Flow → External PDK...** 选择符合 ORFS platform 契约的目录（需含 `config.mk`、LEF/LIB/GDS 等）；**Flow → Import PDK...** 可复制到工程内 `pdk/`。
- **外部 RTL/SDC**：**Flow → Add External RTL... / Import RTL... / External SDC...** 引用或导入 `.v/.sv/.json` 与 `.sdc`；引用模式依赖外部路径授权，导入模式复制到工程 `rtl/`。
- 校验失败时会提示缺失文件/变量；修正后重新验证即可。

## 常见问题

- **首次解包失败/中断**：重新打开 Flow 面板或设置中重试解包；确保设备有足够剩余空间。
- **KLayout/GDS 合并失败**：检查 runtime 中 Python `klayout` 模块是否解包完成。
- **阶段失败**：打开对应 `build/logs/flow/<stage>.log` 查看最后日志；确认 `PLATFORM_DIR` 下所需 LEF/LIB/GDS 存在。
- **ibex 综合失败**：确认使用 `SYNTH_HDL_FRONTEND = slang`（runtime 中 yosys 已内置 slang 前端）且 `VERILOG_INCLUDE_DIRS` 指向 `rtl/vendor/lowrisc_ip/prim/rtl/`。
- **内存/速度**：可在设置中降低/调整 `NUM_CORES`；`gcd` 适合先验证环境，`ibex` 为复杂设计，耗时显著更长。
'''


def convert_md_tree(src_root, out_root, dst_rel, title):
    count = 0
    if not os.path.isdir(src_root):
        log('missing docs dir ' + src_root)
        return count
    for r, d, files in os.walk(src_root):
        d[:] = [x for x in d if x not in {'__pycache__', 'node_modules', '.git'}]
        for f in files:
            if not f.lower().endswith('.md'):
                continue
            src = os.path.join(r, f)
            rel = os.path.relpath(src, src_root)
            out_path = os.path.join(out_root, dst_rel, rel[:-3] + '.html')
            try:
                md = open(src, encoding='utf-8', errors='replace').read()
            except Exception:
                continue
            body = rewrite_links(md_html(md), out_path, src_root, os.path.join(out_root, dst_rel))
            write_html(out_path, os.path.basename(rel)[:-3], body)
            count += 1
    return count


def convert_rst_tree(src_root, out_root, dst_rel, title):
    count = 0
    if not os.path.isdir(src_root):
        return count
    for r, d, files in os.walk(src_root):
        d[:] = [x for x in d if x != '__pycache__']
        for f in files:
            if not f.lower().endswith(('.rst', '.md', '.txt')):
                continue
            src = os.path.join(r, f)
            rel = os.path.relpath(src, src_root)
            out_rel = rel.rsplit('.', 1)[0] + '.html'
            out_path = os.path.join(out_root, dst_rel, out_rel)
            text = open(src, encoding='utf-8', errors='replace').read()
            body = md_html(text) if f.lower().endswith('.md') else rst_html(text)
            body = re.sub(r'href="([^"]+)\.rst"', r'href="\1.html"', body)
            write_html(out_path, os.path.basename(rel).rsplit('.', 1)[0], body)
            count += 1
    return count


def prep_help(stage):
    hp = os.path.join(stage, 'help')
    mkdir(hp)
    write_html(os.path.join(hp, 'studio/example-guide.html'), 'Example Project Guide',
               rewrite_links(md_html(HELP_GUIDE), os.path.join(hp, 'studio/example-guide.html'), None, hp))

    n1 = convert_md_tree(os.path.join(ROOT, 'docs'), hp, 'orfs', 'ORFS')
    n2 = convert_md_tree(os.path.join(ROOT, 'tools/OpenROAD/docs'), hp, 'openroad', 'OpenROAD')
    # README as index fallback / extra page
    for src, dst, title in [
        (os.path.join(ROOT, 'README.md'), os.path.join(hp, 'orfs/README.html'), 'ORFS README'),
        (os.path.join(ROOT, 'tools/OpenROAD/README.md'), os.path.join(hp, 'openroad/README.html'), 'OpenROAD README'),
        (os.path.join(ROOT, 'tools/OpenROAD/openroad/sta/README.md'), os.path.join(hp, 'opensta/README.html'), 'OpenSTA README'),
        (os.path.join(ROOT, 'tools/yosys/README.md'), os.path.join(hp, 'yosys/README.html'), 'Yosys README'),
    ]:
        if os.path.isfile(src):
            body = rewrite_links(md_html(open(src, encoding='utf-8', errors='replace').read()),
                                 dst, None, hp)
            write_html(dst, title, body)
    n3 = convert_md_tree(os.path.join(ROOT, 'tools/OpenROAD/openroad/sta/doc'), hp, 'opensta', 'OpenSTA')
    for src in [os.path.join(ROOT, 'tools/OpenROAD/openroad/sta/doc/index.md')]:
        if os.path.isfile(src):
            dst = os.path.join(hp, 'opensta/index.html')
            body = rewrite_links(md_html(open(src, encoding='utf-8', errors='replace').read()),
                                 dst, None, hp)
            write_html(dst, 'OpenSTA Documentation', body)
    n4 = convert_rst_tree(os.path.join(ROOT, 'tools/yosys/docs/source'), hp, 'yosys', 'Yosys')
    # Ensure each section has an index.html: pick a sensible landing page.
    defaults = {
        'orfs': 'index.html',
        'openroad': 'index.html',
        'opensta': 'index.html',
        'yosys': 'index.html',
        'studio': 'example-guide.html',
    }
    for sec, name in defaults.items():
        target = os.path.join(hp, sec, name)
        if not os.path.exists(target):
            # choose README or first html
            candidates = []
            secdir = os.path.join(hp, sec)
            if os.path.isdir(secdir):
                for r, d, files in os.walk(secdir):
                    for f in files:
                        if f.endswith('.html'):
                            candidates.append(os.path.join(r, f))
            pick = None
            readme = os.path.join(secdir, 'README.html')
            if os.path.isfile(readme):
                pick = readme
            elif candidates:
                pick = sorted(candidates)[0]
            content = ''
            if pick:
                content = open(pick, encoding='utf-8', errors='replace').read()
            write_html(target, sec, content.replace(HTML_HEAD, '').replace('</body></html>', ''))
    write_html(os.path.join(hp, 'index.html'), 'OpenRoad Studio Help', '''
<ul>
<li><a href="studio/example-guide.html">Example Project Guide</a></li>
<li><a href="orfs/index.html">OpenROAD-flow-scripts Documentation</a></li>
<li><a href="openroad/index.html">OpenROAD Documentation</a></li>
<li><a href="opensta/index.html">OpenSTA Documentation</a></li>
<li><a href="yosys/index.html">Yosys Documentation</a></li>
</ul>''')
    with open(os.path.join(hp, 'manifest.json'), 'w') as f:
        json.dump({
            'version': VERSION,
            'entries': {
                'guide': 'studio/example-guide.html',
                'orfs': 'orfs/index.html',
                'openroad': 'openroad/index.html',
                'opensta': 'opensta/index.html',
                'yosys': 'yosys/index.html'
            }
        }, f, indent=2)
    log('help pages: orfs=%d openroad=%d opensta=%d yosys=%d' % (n1, n2, n3, n4))
    return hp


def make_archive(src_dir, archive_path):
    mkdir(os.path.dirname(archive_path))
    # deterministic-ish sorted tar.gz, single root '.' so extraction goes to target dir
    with tarfile.open(archive_path, 'w:gz', compresslevel=1) as tf:
        for root, dirs, files in os.walk(src_dir):
            dirs.sort()
            files.sort()
            for f in files:
                full = os.path.join(root, f)
                rel = os.path.relpath(full, src_dir)
                tf.add(full, arcname=rel, recursive=False)
    return os.path.getsize(archive_path)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--pdks', default='all', help='all | core | comma-separated platform names')
    ap.add_argument('--skip-pdks', action='store_true')
    ap.add_argument('--skip-help', action='store_true')
    ap.add_argument('--stage', default=STAGE)
    ap.add_argument('--out', default=OUT)
    ap.add_argument('--only', default='', help='comma separated components to rebuild; keep the others')
    args = ap.parse_args()

    stage = args.stage
    out = args.out
    only = [x.strip() for x in args.only.split(',') if x.strip()]
    if os.path.exists(stage):
        shutil.rmtree(stage)
    mkdir(stage)
    mkdir(out)
    old_manifest = {}
    if only and os.path.isfile(os.path.join(out, 'manifest.txt')):
        for line in open(os.path.join(out, 'manifest.txt')).read().splitlines():
            parts = line.split('|')
            if len(parts) == 3:
                old_manifest[parts[0]] = line
    if not only:
        # clean old chunks only
        for name in os.listdir(out):
            p = os.path.join(out, name)
            if os.path.isdir(p):
                shutil.rmtree(p)
            else:
                os.remove(p)

    components = []
    if not only or 'runtime' in only:
        log('preparing runtime...')
        rt = prep_runtime(stage)
        log('runtime size %.1f MB' % (sum(os.path.getsize(os.path.join(r, f))
            for r, d, fs in os.walk(rt) for f in fs) / 1048576.0))
        components.append(('runtime', rt))

    pdk_names = []
    if (not only or 'pdks' in only) and not args.skip_pdks:
        log('preparing PDKs...')
        pd, pdk_names = prep_pdks(stage, args.pdks)
        log('pdk size %.1f MB' % (sum(os.path.getsize(os.path.join(r, f))
            for r, d, fs in os.walk(pd) for f in fs) / 1048576.0))
        components.append(('pdks', pd))

    if not only or 'example' in only:
        log('preparing example...')
        ex = prep_example(stage)
        components.append(('example', ex))

    if (not only or 'help' in only) and not args.skip_help:
        log('preparing help...')
        help_dir = prep_help(stage)
        components.append(('help', help_dir))

    manifest_lines = ['version|' + VERSION]
    fresh = {}
    for name, src in components:
        arc = os.path.join(stage, name + '.tar.gz')
        log('packing ' + name + '...')
        size = make_archive(src, arc)
        log('%s archive %.1f MB' % (name, size / 1048576.0))
        chunks = []
        cdir = os.path.join(out, name)
        mkdir(cdir)
        idx = 0
        with open(arc, 'rb') as f:
            while True:
                data = f.read(CHUNK_SIZE)
                if not data:
                    break
                cp = os.path.join(cdir, '%03d.chunk' % idx)
                with open(cp, 'wb') as cf:
                    cf.write(data)
                chunks.append(cp)
                idx += 1
        # Drop stale chunks left over from an older/larger archive.
        for stale in os.listdir(cdir):
            if stale.endswith('.chunk'):
                try:
                    if int(stale.split('.')[0]) >= idx:
                        os.remove(os.path.join(cdir, stale))
                except ValueError:
                    pass
        line = '%s|%d|%d' % (name, size, idx)
        fresh[name] = line
        log('%s chunks=%d' % (name, idx))
    for name in ('runtime', 'pdks', 'example', 'help'):
        if name in fresh:
            manifest_lines.append(fresh[name])
        elif name in old_manifest:
            manifest_lines.append(old_manifest[name])

    shutil.copy2(EXAMPLE_MAKEFILE, os.path.join(out, 'example-Makefile.mk'))
    with open(os.path.join(out, 'manifest.txt'), 'w') as f:
        f.write('\n'.join(manifest_lines) + '\n')
    with open(os.path.join(out, 'version.txt'), 'w') as f:
        f.write(VERSION + '\n')
    total = 0
    for r, d, fs in os.walk(out):
        for f in fs:
            total += os.path.getsize(os.path.join(r, f))
    log('rawfile/orfs total %.1f MB (pdks=%s)' % (total / 1048576.0,
                                                 'all' if args.pdks == 'all' else args.pdks))
    log('done')


if __name__ == '__main__':
    main()

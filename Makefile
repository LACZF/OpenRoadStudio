# Top-level convenience Makefile for OpenRoad Studio.
#
# Single entry point for building the tools and their dependencies and for
# running the RTL-to-GDS flow.  Run "make help" for the full usage.

.DEFAULT_GOAL := help

# ==============================================================================
# Configuration (override on the command line with VAR=VALUE)
# ==============================================================================

# Prefix for the source-built dependencies (cmake, tcl, cudd, lemon,
# or-tools, fetch-cache, qt5).
DEPS_PREFIX ?= $(HOME)/orfs-deps

# Qt5 (GUI toolkit) locations.
QT5_PREFIX ?= $(DEPS_PREFIX)/qt5
QT5_SRC ?= $(DEPS_PREFIX)/qt5-src

# Homebrew prefix (dependency bottles and LLVM).
BREW_PREFIX ?= $(shell command -v brew >/dev/null 2>&1 && brew --prefix)

# Parallel jobs for compilation.
BUILD_THREADS ?= $(shell nproc --all 2>/dev/null || echo 4)

# HarmonyOS GUI host: the "ohos" Qt platform plugin and the OpenROADViewer
# hap that displays the GUI in a native window.
OHOS_DIR ?= $(CURDIR)
ORFS_DIR ?= $(OHOS_DIR)/third_party/OpenROAD-flow-scripts
OHOS_QPA_DIR ?= $(OHOS_DIR)/qpa-ohos
OHOS_VIEWER_DIR ?= $(OHOS_DIR)/OpenROADViewer
# Workbench host side: the daemon that owns terminals, files and plugins, and
# the Rust terminal model compiled into the hap.
OHOS_HOST_DIR ?= $(OHOS_DIR)/host
OHOS_TERM_DIR ?= $(OHOS_DIR)/native/orsterm
OHOS_HOSTD ?= $(OHOS_HOST_DIR)/target/release/orfs-hostd
CARGO ?= cargo
HOST_PORT ?= 46000
# OpenROADViewer hap: product in build-profile.json5 and debug/release mode.
OHOS_VIEWER_PRODUCT ?= default
OHOS_VIEWER_BUILD_MODE ?= debug
OHOS_VIEWER_OUT ?= $(OHOS_VIEWER_DIR)/entry/build/$(OHOS_VIEWER_PRODUCT)/outputs/$(OHOS_VIEWER_PRODUCT)
DEVECO_CLI ?= $(shell command -v devecocli 2>/dev/null)
OHOS_LLVM ?= $(BREW_PREFIX)/opt/ohos-sdk/native/llvm/bin

# Flow design; any flow/designs/<platform>/<design>/config.mk works.
DESIGN_CONFIG ?= $(ORFS_DIR)/flow/designs/nangate45/gcd/config.mk

# --- Internal ----------------------------------------------------------------

QT_VERSION := 5.15.19
QTBASE_SRC = $(QT5_SRC)/qtbase-everywhere-src-$(QT_VERSION)
QTCHARTS_SRC = $(QT5_SRC)/qtcharts-everywhere-src-$(QT_VERSION)
QTCHARTS_BUILD = $(QT5_SRC)/qtcharts-build

# Runtime library path for the Qt host tools (qmake/moc/rcc/uic).
# NB: never add $(BREW_PREFIX)/lib here; its libxml2.so.16 shadows the SDK
# lld's copy and breaks the linker.
QT_HOST_LIBS = $(BREW_PREFIX)/opt/pcre2/lib:$(BREW_PREFIX)/opt/zstd/lib:$(BREW_PREFIX)/opt/zlib/lib

DEPS_INSTALLER = $(ORFS_DIR)/tools/OpenROAD/etc/DependencyInstaller.sh
OPENROAD_BUILDER = $(ORFS_DIR)/tools/OpenROAD/etc/Build.sh
PATCHES_APPLY = $(OHOS_DIR)/patches/apply_patches.sh

.PHONY: help all deps deps-base deps-common qt5 tools patches openroad yosys klayout \
        ohos ohos-qpa ohos-host ohos-host-run ohos-host-selftest ohos-term \
        ohos-viewer ohos-viewer-clean ohos-signature devecocli-check flow gui clean clean-flow
.NOTPARALLEL:

OPENROAD_USE_VIEWER ?= 1

# ==============================================================================
# Help
# ==============================================================================

help:
	@echo "OpenRoad Studio: top-level build and flow driver"
	@echo ""
	@echo "Usage: make [TARGET] [VAR=VALUE ...]"
	@echo ""
	@echo "Main targets:"
	@echo "  all           Build everything: dependencies, Qt5 and all tools."
	@echo "  tools         Build all tools: openroad, yosys and klayout."
	@echo "  flow          Run the RTL-to-GDS flow for DESIGN_CONFIG"
	@echo "                (default: nangate45/gcd)."
	@echo "  gui           Run the flow, then open the final database in the"
	@echo "                OpenROAD GUI (native OpenROADViewer window on"
	@echo "                HarmonyOS)."
	@echo "  ohos          Build the HarmonyOS GUI host: the \"ohos\" Qt"
	@echo "                platform plugin, the orfs-hostd workbench daemon"
	@echo "                and the OpenROADViewer hap."
	@echo "  help          Show this help."
	@echo ""
	@echo "Tools (components):"
	@echo "  openroad      Build and install OpenROAD into tools/install/OpenROAD."
	@echo "                The GUI is enabled automatically when Qt5 is present"
	@echo "                (build it with 'make qt5')."
	@echo "  yosys         Build and install Yosys into tools/install/yosys."
	@echo "  klayout       Install the klayout Python module (GDS merge, DRC/LVS)."
	@echo ""
	@echo "Dependencies:"
	@echo "  deps          All dependencies: Homebrew packages + source builds"
	@echo "                into DEPS_PREFIX. Idempotent; installed parts are"
	@echo "                skipped."
	@echo "  deps-base     Homebrew system packages only."
	@echo "  deps-common   Source-built dependencies into DEPS_PREFIX:"
	@echo "                cmake 4.4.4, tcl 8.6.18, cudd, lemon, or-tools 9.15"
	@echo "                and the CMake FetchContent cache."
	@echo "  qt5           Qt 5.15.19 (qtbase + qtcharts) into DEPS_PREFIX/qt5."
	@echo "                Requires the patched source tree in QT5_SRC."
	@echo ""
	@echo "HarmonyOS GUI host:"
	@echo "  ohos          Build the plugin and the viewer (self-contained hap)."
	@echo "  ohos-qpa      Build the \"ohos\" Qt platform plugin and install it"
	@echo "  ohos-viewer   Build the OpenROADViewer hap (needs devecocli)."
	@echo "  ohos-viewer-clean  Remove the OpenROADViewer build outputs."
	@echo "  ohos-signature     Generate the OpenROADViewer signing materials"
	@echo "                     (once per machine; FORCE=1 overwrites)."
	@echo "  (legacy) ohos-host / ohos-host-run / ohos-host-selftest / ohos-term"
	@echo "                keep the old daemon-backed workbench buildable, but"
	@echo "                the shipped app no longer needs or uses them."
	@echo ""
	@echo "Flow targets:"
	@echo "  flow          Synthesis through routed GDS (yosys -> floorplan ->"
	@echo "                place -> cts -> route -> finish).  Incremental:"
	@echo "                completed stages are skipped."
	@echo "  gui           'flow' + open 6_final.odb in the GUI.  On HarmonyOS"
	@echo "                the GUI opens in the native OpenROADViewer window"
	@echo "                by default; set OPENROAD_USE_VIEWER=0 to serve it"
	@echo "                over VNC on the first free port from 5900 instead."
	@echo "                Blocks until closed."
	@echo ""
	@echo "Housekeeping:"
	@echo "  clean         Remove the flow results/logs/reports/objects for"
	@echo "                DESIGN_CONFIG (same as clean-flow)."
	@echo "  clean-flow    Same as clean."
	@echo ""
	@echo "Variables (override with VAR=VALUE on the command line):"
	@echo "  ORFS_DIR        OpenROAD-flow-scripts submodule (default: third_party/OpenROAD-flow-scripts)."
	@echo "  DEPS_PREFIX     Dependency install prefix (default: ~/orfs-deps)."
	@echo "  QT5_SRC         Qt source tree (default: \$$DEPS_PREFIX/qt5-src)."
	@echo "  BUILD_THREADS   Parallel compilation jobs (default: all cores)."
	@echo "  DESIGN_CONFIG   Flow design config."
	@echo ""
	@echo "GUI runtime variables (export before running openroad -gui):"
	@echo "  OPENROAD_VIEWER_PORT    Loopback port of the OpenROADViewer hap"
	@echo "                          (default: 45678)."
	@echo "  OPENROAD_USE_VIEWER     Set to 0 to serve the GUI over VNC instead"
	@echo "                          of the native OpenROADViewer window."
	@echo "  OPENROAD_GUI_SIZE       VNC framebuffer size, WIDTHxHEIGHT"
	@echo "                          (default: 3120x2080)."
	@echo "  OPENROAD_GUI_SCALE      UI scale on VNC (default: framebuffer"
	@echo "                          height / 1400, snapped to 1/4, in 1..2)"
	@echo "                          and in the viewer (default: 1.5)."
	@echo "  OPENROAD_DOCK_WIDTH     Left/right panel width in vp on VNC and"
	@echo "                          in the viewer (default: 220)."
	@echo "  OPENROAD_CURSOR_SIZE    Mouse cursor size in pixels on VNC."
	@echo "  QT_QPA_PLATFORM         Override the Qt platform plugin entirely."
	@echo ""
	@echo "Examples:"
	@echo "  make deps qt5 openroad                 # first build, with GUI"
	@echo "  make all                               # everything"
	@echo "  make flow DESIGN_CONFIG=./designs/nangate45/ibex/config.mk"
	@echo "  make gui                               # flow + native GUI window"
	@echo ""

# ==============================================================================
# Dependencies
# ==============================================================================

deps: deps-base deps-common

deps-base:
	$(DEPS_INSTALLER) -cmake -base

deps-common:
	$(DEPS_INSTALLER) -cmake -common -prefix=$(DEPS_PREFIX)

# Qt 5.15.19: qtbase + qtcharts from the patched source tree in QT5_SRC.
# "make install" (qmake's qinstall) drops the linker-attached HarmonyOS code
# signature, so every installed binary/library/plugin is re-copied with cp -f
# from the signed build tree.
qt5:
	@test -x "$(QTBASE_SRC)/configure" || { \
	  echo "[ERROR] Qt source tree not found: $(QTBASE_SRC)"; \
	  echo "        QT5_SRC must contain the patched qtbase and qtcharts"; \
	  echo "        $(QT_VERSION) sources (default: \$$DEPS_PREFIX/qt5-src)."; \
	  exit 1; }
	@if [ ! -f "$(QTBASE_SRC)/.qmake.cache" ]; then \
	  echo "[INFO] Configuring qtbase in $(QTBASE_SRC)"; \
	  cd "$(QTBASE_SRC)" && \
	  LD_LIBRARY_PATH="$(QT_HOST_LIBS):$$LD_LIBRARY_PATH" \
	  ./configure -prefix "$(QT5_PREFIX)" -platform linux-clang-libc++ \
	    -opensource -confirm-license -release \
	    -nomake tests -nomake examples \
	    -no-opengl -no-xcb -no-dbus -no-cups -no-icu -no-gtk \
	    -no-warnings-are-errors; \
	fi
	LD_LIBRARY_PATH="$(QT_HOST_LIBS):$$LD_LIBRARY_PATH" \
	$(MAKE) -C "$(QTBASE_SRC)" -j$(BUILD_THREADS)
	LD_LIBRARY_PATH="$(QT_HOST_LIBS):$$LD_LIBRARY_PATH" \
	$(MAKE) -C "$(QTBASE_SRC)" install
	cp -f $(QTBASE_SRC)/bin/* "$(QT5_PREFIX)/bin/"
	cp -f $(QTBASE_SRC)/lib/libQt5*.so* "$(QT5_PREFIX)/lib/"
	cp -rf $(QTBASE_SRC)/plugins/* "$(QT5_PREFIX)/plugins/"
	mkdir -p "$(QT5_PREFIX)/lib"
	cp -Lf $(BREW_PREFIX)/opt/pcre2/lib/libpcre2-16.so.0 "$(QT5_PREFIX)/lib/"
	cp -Lf $(BREW_PREFIX)/opt/zstd/lib/libzstd.so.1 "$(QT5_PREFIX)/lib/"
	cp -Lf $(BREW_PREFIX)/opt/zlib/lib/libz.so "$(QT5_PREFIX)/lib/"
	cp -Lf $(BREW_PREFIX)/opt/libpng/lib/libpng16.so.16 "$(QT5_PREFIX)/lib/"
	@if [ ! -f "$(QTCHARTS_BUILD)/Makefile" ]; then \
	  echo "[INFO] Configuring qtcharts in $(QTCHARTS_BUILD)"; \
	  mkdir -p "$(QTCHARTS_BUILD)"; \
	  cd "$(QTCHARTS_BUILD)" && \
	  LD_LIBRARY_PATH="$(QT_HOST_LIBS):$$LD_LIBRARY_PATH" \
	  "$(QT5_PREFIX)/bin/qmake" "$(QTCHARTS_SRC)/qtcharts.pro"; \
	fi
	LD_LIBRARY_PATH="$(QT_HOST_LIBS):$$LD_LIBRARY_PATH" \
	$(MAKE) -C "$(QTCHARTS_BUILD)" -j$(BUILD_THREADS)
	LD_LIBRARY_PATH="$(QT_HOST_LIBS):$$LD_LIBRARY_PATH" \
	$(MAKE) -C "$(QTCHARTS_BUILD)" install
	cp -f $(QTCHARTS_BUILD)/lib/libQt5*.so* "$(QT5_PREFIX)/lib/"
	@echo "[INFO] Qt installed in $(QT5_PREFIX)"

# ==============================================================================
# Tools
# ==============================================================================

tools: openroad yosys klayout

all: deps qt5 patches tools

# OpenROAD: etc/Build.sh selects the CMake build automatically on HarmonyOS
# and installs into tools/install/OpenROAD, restoring the signed binaries
# itself.  The GUI is enabled when Qt5 is installed (make qt5).
patch-check:
	ORFS_ROOT=$(ORFS_DIR) $(PATCHES_APPLY)

openroad: patch-check
	$(OPENROAD_BUILDER) -prefix=$(ORFS_DIR)/tools/install/OpenROAD \
	  -threads=$(BUILD_THREADS)

# Yosys: build_openroad.sh knows the HarmonyOS flags; -s skips OpenROAD,
# -o selects the local (non-Docker) build.  --no_init skips the recursive
# git-submodule update: the sv-elab/slang submodule trees are already
# populated from the FetchContent cache and GitHub clones are unreliable.
yosys: patch-check
	cd $(ORFS_DIR) && ./build_openroad.sh --no_init -o -s -t $(BUILD_THREADS)

# klayout: Python module built from the patched sdist in tools/klayout.
# --break-system-packages: the Homebrew python marks itself externally
# managed (PEP 668); installing into it is intended here.
klayout:
	PATH="$(BREW_PREFIX)/opt/llvm/bin:$$PATH" \
	CFLAGS="-O2 -fno-emulated-tls -I$(BREW_PREFIX)/include" \
	CXXFLAGS="-O2 -fno-emulated-tls -I$(BREW_PREFIX)/include" \
	python3 -m pip install --break-system-packages --force-reinstall \
	  $(ORFS_DIR)/tools/klayout

# ==============================================================================
# HarmonyOS GUI host
# ==============================================================================

ohos: patch-check ohos-qpa ohos-viewer

devecocli-check:
	@test -n "$(DEVECO_CLI)"

ohos-qpa:
	cmake -S $(OHOS_QPA_DIR) -B $(OHOS_QPA_DIR)/build \
	    -DCMAKE_BUILD_TYPE=Release \
	    -DQt5_DIR=$(QT5_PREFIX)/lib/cmake/Qt5 \
	    -DQt5FontDatabaseSupport_DIR=$(QT5_PREFIX)/lib/cmake/Qt5FontDatabaseSupport \
	    -DCMAKE_C_COMPILER=$(OHOS_LLVM)/clang \
	    -DCMAKE_CXX_COMPILER=$(OHOS_LLVM)/clang++
	cmake --build $(OHOS_QPA_DIR)/build -j $(BUILD_THREADS)
	cp -f $(OHOS_QPA_DIR)/build/platforms/libqohos.so $(QT5_PREFIX)/plugins/platforms/libqohos.so.new
	mv -f $(QT5_PREFIX)/plugins/platforms/libqohos.so.new $(QT5_PREFIX)/plugins/platforms/libqohos.so

ohos-host:
	cd $(OHOS_HOST_DIR) && $(CARGO) build --release
	@echo "[INFO] host daemon: $(OHOS_HOSTD)"

# Foreground: the workbench connects to this, and terminals live in it, so it
# is started once per desktop session rather than per tab.
ohos-host-run: ohos-host
	$(OHOS_HOSTD) --port $(HOST_PORT) --plugin-dir $(OHOS_HOST_DIR)/target/release

ohos-host-selftest: ohos-host
	$(OHOS_HOSTD) --selftest --plugin-dir $(OHOS_HOST_DIR)/target/release

ohos-term:
	cd $(OHOS_TERM_DIR) && $(CARGO) build --release
	mkdir -p $(OHOS_VIEWER_DIR)/entry/libs/arm64-v8a
	cp -f $(OHOS_TERM_DIR)/target/release/liborsterm.so $(OHOS_VIEWER_DIR)/entry/libs/arm64-v8a/liborsterm.so

# Generate the OpenROADViewer signing materials and write them into
# ohos/OpenROADViewer/build-profile.json5 (not tracked; machine specific).
# Needs "devecocli auth login" once.  Pass FORCE=1 to overwrite existing
# materials.
ohos-signature: devecocli-check
	cd $(OHOS_VIEWER_DIR) && $(DEVECO_CLI) signature generate --product $(OHOS_VIEWER_PRODUCT) $(if $(filter 1,$(FORCE)),--force)

ohos-viewer: ohos-term devecocli-check
	cd $(OHOS_VIEWER_DIR) && $(DEVECO_CLI) build --product $(OHOS_VIEWER_PRODUCT) --modules entry@default --build-mode $(OHOS_VIEWER_BUILD_MODE)
	@echo "[INFO] OpenROADViewer hap:" && ls -1 $(OHOS_VIEWER_OUT)/*.hap

ohos-viewer-clean: devecocli-check
	cd $(OHOS_VIEWER_DIR) && $(DEVECO_CLI) build clean

# ==============================================================================
# Flow
# ==============================================================================

flow: patch-check
	$(MAKE) -C $(ORFS_DIR)/flow DESIGN_CONFIG=$(DESIGN_CONFIG)

# QT_QPA_PLATFORM is exported as "offscreen" by flow/scripts/variables.mk,
# which would make the GUI invisible.  Pass the caller's value through so an
# unset variable reaches openroad empty and its own display detection runs.
gui: patch-check
	$(MAKE) -C $(ORFS_DIR)/flow DESIGN_CONFIG=$(DESIGN_CONFIG)
	$(MAKE) -C $(ORFS_DIR)/flow DESIGN_CONFIG=$(DESIGN_CONFIG) gui_final \
	    QT_QPA_PLATFORM=$(QT_QPA_PLATFORM) \
	    OPENROAD_VIEWER_PORT=$(OPENROAD_VIEWER_PORT) \
	    OPENROAD_VIEWER_BUNDLE=com.example.OpenRoad.Studio \
	    OPENROAD_VIEWER_ABILITY=EntryAbility \
	    OPENROAD_USE_VIEWER=$(OPENROAD_USE_VIEWER) \
	    OPENROAD_VIEWER_FPS=$(OPENROAD_VIEWER_FPS) \
	    OPENROAD_GUI_SIZE=$(OPENROAD_GUI_SIZE) \
	    OPENROAD_VNC_VIEWER_BUNDLE=$(OPENROAD_VNC_VIEWER_BUNDLE) \
	    OPENROAD_VNC_VIEWER_ABILITY=$(OPENROAD_VNC_VIEWER_ABILITY)

clean: clean-flow

clean-flow: patch-check
	$(MAKE) -C $(ORFS_DIR)/flow DESIGN_CONFIG=$(DESIGN_CONFIG) clean

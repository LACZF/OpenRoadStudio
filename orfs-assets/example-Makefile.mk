# OpenRoad Studio example project Makefile.
#
# The ORFS runtime, PDK pack and generated design configuration are detected
# automatically when the project is opened inside OpenRoad Studio.  Override
# them with RUNTIME_ROOT=..., PDK_ROOT=..., DESIGN_CONFIG=... when needed.
#
# Run "make help" for the supported commands.

.DEFAULT_GOAL := help

PROJECT_DIR := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
STAGES := synth floorplan place cts route finish

# Auto-detect the bundled runtime: environment, project-relative siblings
# (examples and created projects both live two levels below filesDir), or the
# openroad/make already on PATH from the app terminal.
RUNTIME_ROOT ?= $(shell \
  for d in \
    "$$ORFS_RUNTIME_ROOT" \
    "$(PROJECT_DIR)/../../orfs-runtime" \
    "$(PROJECT_DIR)/../orfs-runtime" \
    "$$(dirname "$$(command -v openroad 2>/dev/null)" 2>/dev/null)/.." \
    "$$(dirname "$$(command -v make 2>/dev/null)" 2>/dev/null)/.." ; do \
    if [ -n "$$d" ] && [ -f "$$d/flow/Makefile" ]; then cd "$$d" && pwd && break; fi; \
  done)

PDK_ROOT ?= $(shell \
  for d in \
    "$$ORFS_PDK_ROOT" \
    "$(RUNTIME_ROOT)/../orfs-pdk" \
    "$(PROJECT_DIR)/../../orfs-pdk" \
    "$(PROJECT_DIR)/../orfs-pdk" ; do \
    if [ -n "$$d" ] && [ -d "$$d" ]; then cd "$$d" && pwd && break; fi; \
  done)

FLOW_HOME := $(RUNTIME_ROOT)/flow
WORK_HOME ?= $(PROJECT_DIR)/build
GEN_CONFIG := $(PROJECT_DIR)/build/generated/design-config.mk
DESIGN_CONFIG ?= $(if $(wildcard $(GEN_CONFIG)),$(GEN_CONFIG),$(PROJECT_DIR)/config.mk)
NUM_CORES ?= 4

# GUI switch: GUI=1 opens the resulting database in the OpenROAD GUI (the
# native OpenROADViewer window on HarmonyOS by default).
GUI ?= 0
QT_QPA_PLATFORM ?=
OPENROAD_USE_VIEWER ?= 1
OPENROAD_VIEWER_PORT ?= 45678
OPENROAD_VIEWER_FPS ?=
OPENROAD_GUI_SIZE ?=
OPENROAD_VNC_VIEWER_BUNDLE ?=
OPENROAD_VNC_VIEWER_ABILITY ?=

SHELL := $(if $(RUNTIME_ROOT),$(RUNTIME_ROOT)/bin/bash,/bin/sh)

export PROJECT_DIR
export DESIGN_DIR := $(PROJECT_DIR)
export DESIGN_HOME := $(PROJECT_DIR)
export DESIGN_CONFIG
export FLOW_HOME
export PLATFORM_HOME := $(PDK_ROOT)
export WORK_HOME
export NUM_CORES
export PATH := $(RUNTIME_ROOT)/bin:$(PATH)
export LD_LIBRARY_PATH := $(RUNTIME_ROOT)/lib:$(LD_LIBRARY_PATH)
export PYTHONHOME := $(RUNTIME_ROOT)/python
export PYTHONPATH := $(RUNTIME_ROOT)/python/lib/python3.15:$(RUNTIME_ROOT)/python/lib/python3.15/site-packages
export QT_PLUGIN_PATH := $(RUNTIME_ROOT)/plugins
export QT_QPA_PLATFORM_PLUGIN_PATH := $(RUNTIME_ROOT)/plugins/platforms
export QT_QPA_FONTDIR := /system/fonts

FLOW_VARS := DESIGN_CONFIG="$(DESIGN_CONFIG)" WORK_HOME="$(WORK_HOME)" \
  FLOW_HOME="$(FLOW_HOME)" PLATFORM_HOME="$(PDK_ROOT)" \
  DESIGN_HOME="$(PROJECT_DIR)" DESIGN_DIR="$(PROJECT_DIR)" \
  PROJECT_DIR="$(PROJECT_DIR)" SHELL="$(SHELL)" \
  OPENROAD_EXE="$(RUNTIME_ROOT)/bin/openroad" \
  OPENSTA_EXE="$(RUNTIME_ROOT)/bin/sta" \
  YOSYS_EXE="$(RUNTIME_ROOT)/bin/yosys" \
  PYTHON_EXE="$(RUNTIME_ROOT)/bin/python3" \
  NUM_CORES="$(NUM_CORES)"

RUN_FLOW = $(MAKE) -C "$(FLOW_HOME)" --no-print-directory $(FLOW_VARS) \
  QT_QPA_PLATFORM=offscreen
RUN_GUI = $(MAKE) -C "$(FLOW_HOME)" --no-print-directory $(FLOW_VARS) \
  QT_QPA_PLATFORM="$(QT_QPA_PLATFORM)" \
  OPENROAD_USE_VIEWER="$(OPENROAD_USE_VIEWER)" \
  OPENROAD_VIEWER_PORT="$(OPENROAD_VIEWER_PORT)" \
  OPENROAD_VIEWER_BUNDLE=com.example.OpenRoad.Studio \
  OPENROAD_VIEWER_ABILITY=EntryAbility \
  OPENROAD_VIEWER_FPS="$(OPENROAD_VIEWER_FPS)" \
  OPENROAD_GUI_SIZE="$(OPENROAD_GUI_SIZE)" \
  OPENROAD_VNC_VIEWER_BUNDLE="$(OPENROAD_VNC_VIEWER_BUNDLE)" \
  OPENROAD_VNC_VIEWER_ABILITY="$(OPENROAD_VNC_VIEWER_ABILITY)"

.PHONY: help check-env all flow run step $(STAGES) gui open gui_final \
  gui_synth gui_floorplan gui_place gui_cts gui_route gui_finish clean clean_all

help:
	@echo "OpenRoad Studio example project"
	@echo ""
	@echo "  make all                 Run every stage: synth -> floorplan -> place -> cts -> route -> finish"
	@echo "  make all GUI=1           Run every stage, then open the final database in the GUI"
	@echo "  make flow | make run     Aliases of 'make all'"
	@echo "  make synth               Run only the synth stage"
	@echo "  make floorplan           Run only the floorplan stage"
	@echo "  make place               Run only the place stage"
	@echo "  make cts                 Run only the cts stage"
	@echo "  make route               Run only the route stage"
	@echo "  make finish              Run only the finish stage"
	@echo "  make <stage> GUI=1       Run one stage, then open its database in the GUI"
	@echo "  make step STAGE=<stage>  Generic single-stage entry [GUI=1 supported]"
	@echo "  make gui                 Run all stages and open the final database in the GUI"
	@echo "  make open                Open the existing final database in the GUI"
	@echo "  make gui_synth           Run synth and open its database in the GUI"
	@echo "  make gui_floorplan|gui_place|gui_cts|gui_route|gui_finish  Same for one stage"
	@echo "  make clean               Remove results, logs, reports and objects"
	@echo ""
	@echo "  GUI=1 uses the native OpenROADViewer window on HarmonyOS by default;"
	@echo "  OPENROAD_USE_VIEWER=0 selects VNC instead."
	@echo ""
	@echo "Detected runtime:   $(RUNTIME_ROOT)"
	@echo "Detected PDK:       $(PDK_ROOT)"
	@echo "Detected config:    $(DESIGN_CONFIG)"
	@echo "Project:            $(PROJECT_DIR)"

check-env:
	@if [ -z "$(RUNTIME_ROOT)" ] || [ ! -f "$(FLOW_HOME)/Makefile" ]; then \
	  echo "ERROR: OpenROAD flow runtime not found."; \
	  echo "       Set RUNTIME_ROOT=/path/to/orfs-runtime or run inside OpenRoad Studio."; \
	  exit 1; fi
	@if [ -z "$(PDK_ROOT)" ] || [ ! -d "$(PDK_ROOT)" ]; then \
	  echo "ERROR: PDK pack not found at '$(PDK_ROOT)'."; \
	  echo "       Set PDK_ROOT=/path/to/orfs-pdk (or PLATFORM_DIR for an external PDK)."; \
	  exit 1; fi
	@if [ ! -f "$(DESIGN_CONFIG)" ]; then \
	  echo "ERROR: design configuration not found: $(DESIGN_CONFIG)"; \
	  exit 1; fi

all: check-env
	+@$(RUN_FLOW) all
	@if [ "$(GUI)" = "1" ]; then \
	  echo "[OpenRoad Studio] Opening final result in GUI..."; \
	  $(RUN_GUI) gui_final; \
	fi

flow: all
run: all

$(STAGES): check-env
	+@$(RUN_FLOW) $@
	@if [ "$(GUI)" = "1" ]; then \
	  echo "[OpenRoad Studio] Opening $@ in GUI..."; \
	  $(RUN_GUI) $(if $(filter finish,$@),gui_final,gui_$@); \
	fi

step: check-env
	@case " $(STAGES) " in \
	  *" $(STAGE) "*) ;; \
	  *) echo "Usage: make step STAGE=<synth|floorplan|place|cts|route|finish> [GUI=1]"; exit 2; ;; \
	esac
	+@$(RUN_FLOW) $(STAGE)
	@if [ "$(GUI)" = "1" ]; then \
	  echo "[OpenRoad Studio] Opening $(STAGE) in GUI..."; \
	  $(RUN_GUI) $(if $(filter finish,$(STAGE)),gui_final,gui_$(STAGE)); \
	fi

gui: check-env
	+@$(RUN_FLOW) all
	+@$(RUN_GUI) gui_final

open: check-env
	+@$(RUN_GUI) gui_final

gui_final: check-env
	+@$(RUN_GUI) gui_final

gui_synth gui_floorplan gui_place gui_cts gui_route gui_finish: gui_%: check-env
	+@$(RUN_FLOW) $*
	+@$(RUN_GUI) $(if $(filter finish,$*),gui_final,gui_$*)

clean: check-env
	+@$(RUN_FLOW) clean_all

clean_all: clean

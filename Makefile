# Root Makefile — ucie-cxl-bridge
# Standard DV gate targets consistent with other RTL repos in this workspace.
# Delegates to verification/directed/ (simulation) and verification/formal/ (SymbiYosys).

SBY ?= sby

VERILATOR ?= verilator
VERILATOR_ROOT := $(shell v=$$(command -v verilator 2>/dev/null); [ -n "$$v" ] && realpath "$$(dirname "$$v")/../share/verilator")
VERILATOR_INC  := $(VERILATOR_ROOT)/include
VERILATOR_CPP  := $(VERILATOR_INC)/verilated.cpp $(VERILATOR_INC)/verilated_cov.cpp \
                  $(VERILATOR_INC)/verilated_threads.cpp

BRIDGE_SRCS := src/async_fifo.v src/cdc_sync.v src/credit_counter.v \
               src/credit_pulse_sync.v src/reset_drain.v src/reset_sync.v \
               src/cxl_ucie_bridge.v
COV_DIR := sim/obj_dir_cov

.PHONY: rr-build rr rr-triage rr-replay help lint sim regress stress coverage formal ci cocotb test check clean waves wave gtkwave

help:
	@echo "ucie-cxl-bridge — common targets"
	@echo ""
	@echo "  make lint      — Verilator --lint-only on all RTL modules"
	@echo "  make sim       — Icarus directed simulation (default + smoke)"
	@echo "  make stress    — Icarus simulation with heavy backpressure stress"
	@echo "  make cocotb    — cocotb functional DV tier (alias: make test)"
	@echo "  make test      — alias for make cocotb"
	@echo "  make check     — lint + sim (light local gate)"
	@echo "  make regress   — lint + sim (fast CI gate)"
	@echo "  make coverage  — Verilator C++ coverage (stub; see doc/PLAN.md)"
	@echo "  make formal    — SymbiYosys BMC + cover (sync_fifo, reset_drain, bridge)"
	@echo "  make ci        — regress + formal (comprehensive)"
	@echo "  make waves     — dump the default sim run (directed smoke + random-traffic"
	@echo "                   stress phase) to build/waves.vcd (SEED=n reseeds it)"
	@echo "  make wave      — waves with a fresh random SEED (SEED=n replays), then open"
	@echo "                   it in GTKWave with the curated layout, zoomed to fit"
	@echo "  make gtkwave   — fixed-seed waves, then GTKWave (blocking)"
	@echo "  make clean     — remove simulation build artifacts"
	@echo ""
	@echo "  See DV_STANDARDS.md for the common target vocabulary shared"
	@echo "  across this maintainer's RTL/DV repos."
	@echo ""
	@echo "  Subdirectory targets:"
	@echo "    make -C verification/directed [lint|sim|stress|vcd|gtkwave|clean]"
	@echo "    make -C verification/formal   [all|sync_fifo|reset_drain|cxl_ucie_bridge|clean]"
	@echo "    make -C verification/uvm      (VCS UVM stub — local only)"
	@echo "  rr-build / rr N=<n> JOBS=<j> [SEED=<s>] / rr-triage RUN=<dir> / rr-replay - random regression (verification/random/README.md)"
	@echo "  swarm      Swarm A (verification) via Claude Code; swarm-rr = Swarm B (random regression); swarm-dry = show the command"
	@echo "  batch      the Railway batch (docker/entrypoint.sh ci); board = swarm status; heavy T=<t> = one heavy target at a time"
	@echo "  swarm-profile / swarm-kit-check   print .claude/swarm.env / check kit drift (shared kit: markrthomas/dv-swarm-kit)"

# Verilator RTL lint (no testbench; delegates to directed/ which runs from repo root).
lint:
	$(MAKE) -C verification/directed lint

# Icarus directed simulation.
sim:
	$(MAKE) -C verification/directed sim

# Phase 9 external credit-advertisement directed test.
credit:
	$(MAKE) -C verification/directed credit

# Icarus simulation with heavy backpressure stress.
stress:
	$(MAKE) -C verification/directed stress

# light local gate: lint + sim.
check: lint sim
	@echo "[CHECK] lint + directed sim PASSED"

# fast CI gate.
regress: lint sim credit rr-replay
	@echo "[REGRESS] lint + directed sim + credit + rr-replay PASSED"

# coverage: Verilator --coverage build + run; emits sim/coverage.info (lcov format).
coverage:
	@command -v $(VERILATOR) >/dev/null 2>&1 || { echo "[COVERAGE] verilator not on PATH; skipping"; exit 0; }
	rm -rf $(COV_DIR)
	$(VERILATOR) --coverage -cc $(BRIDGE_SRCS) --top-module cxl_ucie_bridge \
		--Mdir $(COV_DIR) -Isrc -Wno-DECLFILENAME -Wno-WIDTH -Wno-fatal
	$(MAKE) -C $(COV_DIR) -f Vcxl_ucie_bridge.mk
	g++ -DVM_COVERAGE=1 -o $(COV_DIR)/sim_cov \
		sim/sim_main.cpp $(COV_DIR)/Vcxl_ucie_bridge__ALL.a \
		-I$(COV_DIR) -I$(VERILATOR_INC) -I$(VERILATOR_INC)/vltstd \
		$(VERILATOR_CPP) -pthread -lm
	cd $(COV_DIR) && ./sim_cov
	@if command -v verilator_coverage >/dev/null 2>&1; then \
		verilator_coverage --write-info ../coverage.info $(COV_DIR)/coverage.dat; \
		echo "[COVERAGE] sim/coverage.info written"; \
	else \
		echo "[COVERAGE] coverage.dat in $(COV_DIR) (install verilator for lcov export)"; \
	fi

# SymbiYosys formal verification (requires OSS CAD Suite or standalone sby).
formal:
	@if command -v $(SBY) >/dev/null 2>&1; then \
		$(MAKE) -C verification/formal; \
	else \
		echo "[FORMAL] $(SBY) not found; install SymbiYosys (OSS CAD Suite) to run formal"; \
	fi

# Comprehensive local run.
ci: regress formal
	@echo "[CI] regress + formal PASSED"

# Waveform dump: the default sim run (directed smoke phases + the always-on
# randomized-traffic stress loop in tb_cxl_ucie_bridge.v) to build/waves.vcd.
# SEED=<n> reseeds the stress traffic (+seed); unset keeps the fixed default.
waves:
	$(MAKE) -C verification/directed vcd

# wave: one random run end to end — the same sim with a fresh random SEED each
# run (printed; SEED=<n> replays), PASS/FAIL from the log, then GTKWave with the
# curated layout zoomed to fit (verification/directed/zoom_full.tcl). Waves open
# on a FAIL too; a missing gtkwave is a clean skip. `gtkwave` keeps the old
# fixed-seed dump + blocking viewer.
DIR_DIR   := verification/directed
WAVE_SEED := $(or $(SEED),$(shell echo $$(( $$(od -An -N4 -tu4 /dev/urandom) % 2147483646 + 1 ))))
wave:
	@echo "[WAVE] directed + random stress with seed: SEED=$(WAVE_SEED)"
	@mkdir -p $(DIR_DIR)/build
	-$(MAKE) -C $(DIR_DIR) vcd SEED=$(WAVE_SEED) | tee $(DIR_DIR)/build/wave.log
	@if grep -q "^PASS stress " $(DIR_DIR)/build/wave.log && ! grep -q "^FAIL" $(DIR_DIR)/build/wave.log; then \
		echo "[WAVE] PASS (SEED=$(WAVE_SEED))"; \
	else echo "[WAVE] *** TEST FAILED (SEED=$(WAVE_SEED)) — opening waves for debug ***"; fi
	@if command -v gtkwave >/dev/null 2>&1; then \
		echo "[WAVE] opening $(DIR_DIR)/build/waves.vcd with cxl_ucie_bridge.gtkw"; \
		cd $(DIR_DIR) && exec gtkwave -S zoom_full.tcl build/waves.vcd cxl_ucie_bridge.gtkw; \
	else \
		echo "[WAVE] gtkwave not on PATH — VCD is at $(DIR_DIR)/build/waves.vcd"; \
	fi

gtkwave:
	$(MAKE) -C verification/directed gtkwave

cocotb:
	$(MAKE) -C verification/cocotb

# cross-repo alias for cocotb.
test: cocotb

clean:
	$(MAKE) -C verification/directed clean
	rm -rf $(COV_DIR) sim/coverage.info

# random regression (verification/random/): seeded runs of the directed TB scoreboard
RR_PY := python3 verification/random/rr.py
rr-build:
	$(RR_PY) build
rr: rr-build
	$(RR_PY) run --n $(or $(N),10) --jobs $(or $(JOBS),2) --seed $(or $(SEED),1)
rr-triage:
	@test -n "$(RUN)" || { echo "usage: make rr-triage RUN=<dir>"; exit 2; }
	$(RR_PY) triage $(RUN)
rr-replay: rr-build
	$(RR_PY) replay

# shared swarm/infra targets (markrthomas/dv-swarm-kit)
include swarm.mk

# shared DV metrics targets: metrics dashboard rr-metrics railway-import (markrthomas/dv-swarm-kit)
include metrics/metrics.mk

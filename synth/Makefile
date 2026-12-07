# Synthesis with free tools: Yosys, nextpnr (himbaechel, Gowin) and
# Apicula's gowin_pack, all from the OSS CAD Suite
# (github.com/YosysHQ/oss-cad-suite-build); openFPGALoader to load.
#
#   make            build/primer20k_ie.fs: the Ethernet self test for the
#                   Tang Primer 20K with its Dock (see README.md)
#   make load       ... into the FPGA (gone at power off)
#   make flash      ... into the board's flash
#   make mega138k   the self test for the Tang Mega 138K, with Gowin's
#                   own tools (GOWIN=...); needs its pins filled in
#   make sim138     that design in simulation
#   make sim        the same design in simulation, with a host on the
#                   cable that pings it (Verilator)
#   make gatesim    the synthesized netlists in simulation: the board's
#                   test bench (Icarus) and the self test (Verilator)
#   make ooc        the MII version of the Ethernet board by itself,
#                   placed and routed with its pins folded away: a
#                   resource and timing report, no bit stream
#   make clean
#
# IP=a.b.c.d and MAC=xx:xx:xx:xx:xx:xx set the self test's addresses.
# OSS is where the suite is unpacked.
OSS       ?= /home/brad/verilog/oss-cad-suite
YOSYS      = $(OSS)/bin/yosys
NEXTPNR    = $(OSS)/bin/nextpnr-himbaechel
PACK       = $(OSS)/bin/gowin_pack
LOADER     = $(OSS)/bin/openFPGALoader
VERILATOR ?= verilator
IVERILOG  ?= $(OSS)/bin/iverilog
VVP       ?= $(OSS)/bin/vvp

# Tang Primer 20K
DEVICE  ?= GW2A-LV18PG256C8/I7
FAMILY  ?= GW2A-18
BOARD   ?= tangprimer20k

IP      ?= 192.168.1.86
MAC     ?= 02:60:8c:53:32:01
IPV      = 32'h$(shell printf '%02x%02x%02x%02x' $(subst ., ,$(IP)))
MACV     = 48'h$(subst :,,$(MAC))

IE     = ../i82586
RMII   = $(IE)/mie.v $(IE)/i82586_rmii.v $(IE)/i82586_ctl.v \
         $(IE)/i82586_tx_mii.v $(IE)/i82586_rx_mii.v $(IE)/i82586_fifo.v
MII    = $(IE)/mie.v $(IE)/i82586_mii.v $(IE)/i82586_ctl.v \
         $(IE)/i82586_tx_mii.v $(IE)/i82586_rx_mii.v $(IE)/i82586_fifo.v
TOP    = primer20k_ie.v ie_selftest.v mdio_setup.v

B = build

all: $(B)/primer20k_ie.fs

$(B)/primer20k_ie.json: $(TOP) $(RMII)
	mkdir -p $(B)
	$(YOSYS) -q -l $(B)/synth.log -p "read_verilog -Die_rmii $(TOP) $(RMII); \
	    chparam -set IP $(IPV) -set MAC $(MACV) primer20k_ie; \
	    synth_gowin -top primer20k_ie -family gw2a -json $@; \
	    tee -o $(B)/stat.txt stat"

$(B)/primer20k_ie_pnr.json: $(B)/primer20k_ie.json primer20k_ie.cst
	$(NEXTPNR) --json $< --write $@ --device $(DEVICE) \
	    --vopt family=$(FAMILY) --vopt cst=primer20k_ie.cst \
	    --freq 50 --report $(B)/report.json -l $(B)/pnr.log -q
	@grep -E "Max frequency for clock|Info:.*(LUT4|DFF|BSRAM|RAM16SDP4|ALU|IOB):" \
	    $(B)/pnr.log | sort -u

$(B)/primer20k_ie.fs: $(B)/primer20k_ie_pnr.json
	$(PACK) -d $(FAMILY) -o $@ $<

load: $(B)/primer20k_ie.fs
	$(LOADER) -b $(BOARD) $<

flash: $(B)/primer20k_ie.fs
	$(LOADER) -b $(BOARD) -f $<

# ---- the same design in simulation ----
SIMSRC = sim/sim_top.v sim/mdio_phy_model.v $(IE)/rmii_phy_model.v

$(B)/sim/Vsim_top: $(TOP) $(RMII) $(SIMSRC) sim/sim_main.cpp $(IE)/ie_wire.h
	$(VERILATOR) --cc -O2 -Wno-fatal -Wno-WIDTH -Die_rmii --Mdir $(B)/sim \
	    $(SIMSRC) $(TOP) $(RMII) --top-module sim_top \
	    --exe sim/sim_main.cpp -CFLAGS "-O2 -I$(abspath $(IE))"
	$(MAKE) -C $(B)/sim -f Vsim_top.mk

sim: $(B)/sim/Vsim_top
	$(B)/sim/Vsim_top

# ---- Tang Mega 138K: Gowin's own tools ----
# The free tools do not get this chip through place and route yet, so
# this one is built with Gowin EDA (GOWIN = its IDE directory).
GOWIN ?= /opt/gowin/IDE
M138   = mega138k_ie.v mie_rgmii.v $(IE)/i82586_rgmii.v $(IE)/i82586_ctl.v \
         $(IE)/i82586_tx_mii.v $(IE)/i82586_rx_mii.v $(IE)/i82586_fifo.v \
         ie_selftest.v mdio_setup.v

mega138k: $(M138) mega138k_ie.cst mega138k_ie.sdc mega138k_ie.tcl
	@if grep -q 'TODO_' mega138k_ie.cst; then \
	    echo "mega138k_ie.cst still has pins to fill in:"; \
	    grep -o 'TODO_[A-Z0-9_]*' mega138k_ie.cst | sort -u | tr '\n' ' '; \
	    echo; exit 1; fi
	$(GOWIN)/bin/gw_sh mega138k_ie.tcl

$(B)/sim138/Vsim_top: $(M138) sim/sim_top138.v sim/mdio_phy_model.v \
        $(IE)/rgmii_phy_model.v sim/sim_main.cpp $(IE)/ie_wire.h
	$(VERILATOR) --cc -O2 -Wno-fatal -Wno-WIDTH -I$(IE) --Mdir $(B)/sim138 \
	    sim/sim_top138.v sim/mdio_phy_model.v $(IE)/rgmii_phy_model.v \
	    $(M138) --top-module sim_top \
	    --exe sim/sim_main.cpp -CFLAGS "-O2 -I$(abspath $(IE))"
	$(MAKE) -C $(B)/sim138 -f Vsim_top.mk

sim138: $(B)/sim138/Vsim_top
	$(B)/sim138/Vsim_top

# ---- the synthesized netlist in simulation ----
# The self test again, on what Yosys made of it (with the PHY reset time
# and the UART divider of the simulation), and the board's own test
# bench on the synthesized board.
CELLS = $(OSS)/share/yosys/gowin/cells_sim.v

$(B)/cells.v: sim/mkcells.py sim/gowin_bsram_sim.v
	mkdir -p $(B)
	python3 sim/mkcells.py $(CELLS) sim/gowin_bsram_sim.v > $@

$(B)/gate.v: $(TOP) $(RMII)
	mkdir -p $(B)
	$(YOSYS) -q -l $(B)/gate_synth.log -p "read_verilog -Die_rmii $(TOP) $(RMII); \
	    chparam -set RST_BITS 4 -set BAUD_DIV 8 primer20k_ie; \
	    synth_gowin -top primer20k_ie -family gw2a; \
	    write_verilog -noattr $@"

$(B)/gsim/Vsim_top: $(B)/gate.v $(B)/cells.v $(SIMSRC) sim/sim_main.cpp
	sed 's/primer20k_ie #(.*) dut/primer20k_ie dut/' sim/sim_top.v \
	    > $(B)/sim_top_gate.v
	$(VERILATOR) --cc -O2 -Wno-fatal -Wno-lint -Wno-style \
	    -Wno-TIMESCALEMOD -Wno-SPECIFYIGN --Mdir $(B)/gsim \
	    $(B)/sim_top_gate.v $(B)/gate.v $(B)/cells.v \
	    sim/mdio_phy_model.v $(IE)/rmii_phy_model.v --top-module sim_top \
	    --exe sim/sim_main.cpp -CFLAGS "-O2 -I$(abspath $(IE))"
	$(MAKE) -C $(B)/gsim -f Vsim_top.mk

$(B)/gate_mie.v: $(RMII)
	mkdir -p $(B)
	$(YOSYS) -q -l $(B)/gate_mie.log -p "read_verilog -Die_rmii $(RMII); \
	    chparam -set MEMBITS 16 -set LOOP_MUX 0 \
	        -set ETHER 48'h080020010203 mie; \
	    synth_gowin -top mie -family gw2a; write_verilog -noattr $@"

gatesim: $(B)/gsim/Vsim_top $(B)/gate_mie.v $(B)/cells.v
	python3 sim/mktbgate.py $(IE)/tb_ie.v > $(B)/tb_gate.v
	$(IVERILOG) -g2005 -Die_rmii -Die_nocol -Die_duplex -o $(B)/tb_gate.vvp $(B)/tb_gate.v
	$(VVP) $(B)/tb_gate.vvp | grep '^[PF][A-Z]*: '
	$(B)/gsim/Vsim_top

# ---- fit and timing of the MII board, no pins ----
MEMBITS ?= 16

$(B)/ooc.json: $(MII) ooc_wrap.v
	mkdir -p $(B)
	$(YOSYS) -q -l $(B)/ooc_synth.log -p "read_verilog -Die_mii \
	    -DMEMBITS=$(MEMBITS) $(MII) ooc_wrap.v; \
	    synth_gowin -top ooc_wrap -family gw2a -json $@; \
	    tee -o $(B)/ooc_stat.txt stat"

ooc: $(B)/ooc.json
	$(NEXTPNR) --json $< --device $(DEVICE) --vopt family=$(FAMILY) \
	    --vopt cst=ooc_pg256.cst \
	    --report $(B)/ooc_report.json -l $(B)/ooc_pnr.log -q || true
	@grep -E "Max frequency for clock|Info:.*(LUT4|DFF|BSRAM|RAM16SDP4|ALU|IOB):" \
	    $(B)/ooc_pnr.log | sort -u

clean:
	rm -rf $(B)

.PHONY: all load flash sim gatesim ooc mega138k sim138 clean

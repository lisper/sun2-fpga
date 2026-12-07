# A Sun-2/120 around the Verilog 68010 (../m68010_core.v), under Verilator.
# sun2_sim.cpp models the rest of the machine; see its header.
#
#   make            build obj_dir/Vm68010_core
#   make prom       run the boot PROM; the console is stdin/stdout,
#                   Ctrl-E quits.  With no disk the PROM keeps trying to
#                   auto-boot; -x 'Boot: sd' '\b' sends a break.
#   make fetch      download and unpack the SunOS 3.2 Sun-2 tapes into
#                   $(SUNOS) (needs curl, 7z and tar)
#   make disk       make sunos.img: a labelled disk with the miniroot
#   make sunos      boot the SunOS 3.2 miniroot to a single user shell
#                   and leave you at its "#" prompt
#   make autoboot   the same from a disk the PROM boots by itself
#                   (sunos_a.img: miniroot in partition a, boot block)
#
# Verilator 4 or 5.  About 9 million clocks a second; the PROM self test
# and the boot take about 2.5 billion clocks (five minutes).

VERILATOR ?= verilator
PYTHON    ?= python3
PROM      ?= ../../media/sun2-multi-rev-R.bin
SUNOS     ?= sunos32
TAPE1      = $(SUNOS)/sunos_3.2_sun2/tape1
DISK      ?= sunos.img
URL        = https://archive.org/download/Soupwizard_SunOS_Sun2_Archive/sunos_3.2_sun2.tar.7z

SIM = obj_dir/Vm68010_core
comma = ,
empty =
space = $(empty) $(empty)
TAPEFILES = $(subst $(space),$(comma),$(foreach n,01 02 03 04 05 06 07 08 09 10,$(TAPE1)/$(n)))

$(SIM): ../m68010_core.v sun2_sim.cpp sun2_dev.h
	$(VERILATOR) --cc -O2 -Wno-fatal -Wno-WIDTH ../m68010_core.v \
	    --top-module m68010_core --exe sun2_sim.cpp -CFLAGS -O2
	$(MAKE) -C obj_dir -f Vm68010_core.mk

prom: $(SIM)
	$(SIM) -prom $(PROM)

fetch:
	mkdir -p $(SUNOS)
	curl -sSfL -o $(SUNOS)/sunos_3.2_sun2.tar.7z $(URL)
	cd $(SUNOS) && 7z x -y sunos_3.2_sun2.tar.7z && tar xf sunos_3.2_sun2.tar

$(DISK): mkdisk.py $(TAPE1)/06
	$(PYTHON) mkdisk.py $@ $(TAPE1)/06

disk: $(DISK)

# The PROM's auto-boot finds no boot block on the disk and drops to its
# monitor; from there boot the tape's boot program, and with that the
# kernel in the miniroot (partition b), asking for the root device.
sunos: $(SIM) $(DISK)
	$(SIM) -prom $(PROM) -tape $(TAPEFILES) -disk $(DISK) \
	    -x '>' 'b st()\r' -x 'Boot: ' '' \
	    -x 'Boot: ' 'sd(0,0,1)vmunix -as\r' -x 'root device? ' 'sd0*\r'

# A disk the PROM boots by itself: the miniroot in partition a and the
# boot block (usr/mdec/bootsd, from the "usr" tar file on tape 2) in
# front of it.  sd(0,0,0) -> bootsd -> /boot -> /vmunix, no tape and
# nothing to type.  rtl/regress.sh sunos boots the same disk on the TTL
# board model.
BOOTSD = $(SUNOS)/mdec/bootsd

$(BOOTSD): $(SUNOS)/sunos_3.2_sun2/tape2/06
	tar -xf $< -C $(SUNOS) ./mdec/bootsd
	touch $@

sunos_a.img: mkdisk.py $(TAPE1)/06 $(BOOTSD)
	$(PYTHON) mkdisk.py $@ $(TAPE1)/06 $(BOOTSD)

autoboot: $(SIM) sunos_a.img
	$(SIM) -prom $(PROM) -disk sunos_a.img

# ---- with the Ethernet board (../../i82586) ----
# The same machine with mie.v/i82586.v next to the processor.  "make
# sunos_ie" boots the miniroot, brings ie0 up as 192.9.200.1 and lets
# the host at the other end of the cable ping it; the frames go to
# ie.pcap.
IEDIR = ../../i82586
IESRC = $(IEDIR)/sim_ie.v $(IEDIR)/mie.v $(IEDIR)/i82586.v \
        $(IEDIR)/i82586_ctl.v $(IEDIR)/i82586_tx.v $(IEDIR)/i82586_rx.v \
        $(IEDIR)/i82586_fifo.v

obj_ie/Vsim_ie: ../m68010_core.v $(IESRC) $(IEDIR)/ie_wire.h sun2_sim.cpp sun2_dev.h
	$(VERILATOR) --cc -O2 -Wno-fatal -Wno-WIDTH --Mdir obj_ie \
	    ../m68010_core.v $(IESRC) --top-module sim_ie \
	    --exe sun2_sim.cpp -CFLAGS "-O2 -DWITH_IE -I$(abspath $(IEDIR))"
	$(MAKE) -C obj_ie -f Vsim_ie.mk

ie: obj_ie/Vsim_ie

sunos_ie: obj_ie/Vsim_ie sunos_a.img
	obj_ie/Vsim_ie -prom $(PROM) -disk sunos_a.img -ieping 5 -iepcap ie.pcap \
	    -x '# ' '/etc/ifconfig ie0 192.9.200.1 up\r'

# ... and the same with the MII version of the chip (i82586_mii.v, for a
# PHY such as the RTL8201F) and a PHY model in front of the cable
IEMII = $(IEDIR)/i82586_mii.v $(IEDIR)/i82586_tx_mii.v \
        $(IEDIR)/i82586_rx_mii.v $(IEDIR)/mii_phy_model.v

obj_iemii/Vsim_ie: ../m68010_core.v $(IESRC) $(IEMII) $(IEDIR)/ie_wire.h sun2_sim.cpp sun2_dev.h
	$(VERILATOR) --cc -O2 -Wno-fatal -Wno-WIDTH --Mdir obj_iemii -Die_mii \
	    ../m68010_core.v $(IESRC) $(IEMII) --top-module sim_ie \
	    --exe sun2_sim.cpp -CFLAGS "-O2 -DWITH_IE -I$(abspath $(IEDIR))"
	$(MAKE) -C obj_iemii -f Vsim_ie.mk

ie_mii: obj_iemii/Vsim_ie

sunos_ie_mii: obj_iemii/Vsim_ie sunos_a.img
	obj_iemii/Vsim_ie -prom $(PROM) -disk sunos_a.img -ieping 5 -iepcap ie.pcap \
	    -x '# ' '/etc/ifconfig ie0 192.9.200.1 up\r'

# ---- random instruction comparison against Musashi ----
# MUSASHI is a built Musashi tree (github.com/kstenerud/Musashi: make
# m68kops.c, then compile m68kcpu.c m68kops.c m68kdasm.c
# softfloat/softfloat.c with -DM68K_EMULATE_PMMU=0).
MUSASHI ?= ../../../Musashi
MUSOBJ   = $(MUSASHI)/m68kcpu.o $(MUSASHI)/m68kops.o $(MUSASHI)/m68kdasm.o \
           $(MUSASHI)/softfloat.o

obj_fuzz/Vm68010_core: ../m68010_core.v fuzz.cpp
	$(VERILATOR) --cc -O2 -Wno-fatal -Wno-WIDTH --public-flat-rw \
	    --Mdir obj_fuzz ../m68010_core.v --top-module m68010_core \
	    --exe fuzz.cpp -CFLAGS "-O2 -I$(abspath $(MUSASHI))" \
	    -LDFLAGS "$(abspath $(MUSOBJ)) -lm"
	$(MAKE) -C obj_fuzz -f Vm68010_core.mk

fuzz: obj_fuzz/Vm68010_core
	obj_fuzz/Vm68010_core -n 2000000

clean:
	rm -rf obj_dir obj_fuzz obj_ie obj_iemii

.PHONY: prom fetch disk sunos autoboot ie sunos_ie ie_mii sunos_ie_mii fuzz clean

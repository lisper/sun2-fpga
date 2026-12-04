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
	rm -rf obj_dir obj_fuzz

.PHONY: prom fetch disk sunos autoboot fuzz clean

#!/bin/sh
# regress.sh - regression tests for the TTL board model
#
#   ./regress.sh            PAL vectors, part models, SCSI board, PROM boot
#   ./regress.sh pals       only the PAL function-table vectors (seconds)
#   ./regress.sh chips      only the TTL part model checks (seconds)
#   ./regress.sh sc         only the SCSI board by itself (seconds)
#   ./regress.sh prot       only the MMU protection check (seconds)
#   ./regress.sh ie         only the Ethernet board by itself (seconds)
#   ./regress.sh unit       pals, chips, sc, prot and ie
#   ./regress.sh boot       only the PROM boot (about 2 minutes)
#   SIM=cver ./regress.sh boot         the boot under cver (about 12 min)
#   SIM=iverilog ./regress.sh boot     the boot under Icarus (about 25 min)
#   UNITSIM=cver ./regress.sh unit     pals, chips and sc under cver
#   ./regress.sh sunos      boot SunOS 3.2 from the SCSI board to a shell
#                           prompt (Verilator, about 1 hour; not part of
#                           "all").  SUNOS_SD=1: through the SD card
#                           interface instead of the file disk.
#                           SUNOS_ETHER=1: with the Ethernet board in
#                           a slot as well.
#   ./regress.sh compare    the boot under Verilator, cver and Icarus at
#                           the same time, and their results side by side
#                           (as long as the slowest, about 25 min)
#
# Boot test: the boot PROM runs on the Verilog 68010 (../cpu) until the
# monitor prompt appears on the console SCC.  The video board is left
# out (+define+novideo) so that the PROM talks to the serial port.  What it printed has to
# match regress_serial.golden.
#
# PAL test: paltest.py turns the FUNCTION TABLE at the end of each .pal
# file into a testbench for the Verilog model of that PAL.
# regress_pals.golden records which PALs are expected to pass; a PAL
# that passes may not start failing again.
#
# Chip test: tb_chips.v checks TTL part models against their data
# sheets; regress_chips.golden records the expected result.
#
# SCSI board test: tb_sc.v drives sc_core.v over its Multibus pins the
# way the PROM's driver does, with the file disk (sc_disk_sim.v), with an
# SDHC card and with a byte addressed SD card (sd_spi.v and
# sd_card_model.v); regress_sc.golden records the expected result.
#
# Protection test: tb_prot.v runs a 40 word test ROM (prot_rom_[hl].v)
# on the board: writes to a page that is valid but not writable have to
# end in a bus error, as user data and as supervisor data.
#
# Ethernet board test: ../i82586/test.sh runs ../i82586/tb_ie.v, which
# drives mie.v over its Multibus pins the way the SunOS driver does and
# plays the transceiver at the other side.
#
# SunOS boot: tb_sunos.v, the board with the SCSI board in a Multibus
# slot.  The disk is regress_work/sunos_a.img, made here from the SunOS
# 3.2 tapes in ../cpu/sim/sunos32 ("make -C ../cpu/sim fetch" gets them).
#
# Tools: VERILATOR_ROOT, CVER, IVERILOG and VVP may be set in the
# environment.  cver has to be the 32 bit build.

cd "$(dirname "$0")" || exit 2
: "${SIM:=verilator}"
: "${VERILATOR_ROOT:=/home/brad/verilog/verilator}"
: "${CVER:=/home/brad/verilog/gplcver-2.12a.src/bin/cver}"
: "${UNITSIM:=iverilog}"
: "${IVERILOG:=iverilog}"
: "${VVP:=vvp}"
: "${MAXMS:=8000}"
export VERILATOR_ROOT
W=regress_work
mkdir -p $W
what=${1:-all}
rc=0

# usim tb.v out.txt log: run one small testbench under $UNITSIM
usim() {
    case $UNITSIM in
    cver)
	$CVER -q -l $3 $1 > $2 2>&1 && ! grep -q '^\*\*.*ERROR' $2
	;;
    *)
	$IVERILOG -g2005 -o $W/usim.vvp $1 2> $3 && $VVP $W/usim.vvp > $2
	;;
    esac
}

pals() {
    : > $W/pals.out
    for u in u211 u212 u213 u316 u415 u602 u718; do
	python3 paltest.py $u > $W/tb_pal_$u.v || exit 2
	if usim $W/tb_pal_$u.v $W/pal_$u.txt $W/pal_$u.log
	then
	    grep '^[PF][A-Z]*: ' $W/pal_$u.txt | tail -1 | tee -a $W/pals.out
	else
	    echo "FAIL: $u does not compile (see $W/pal_$u.log)" |
		tee -a $W/pals.out
	fi
    done
    sed 's/,.*//' $W/pals.out > $W/pals.sum
    if cmp -s $W/pals.sum regress_pals.golden; then
	echo "PALS: as expected"
    else
	echo "PALS: differs from regress_pals.golden"
	diff regress_pals.golden $W/pals.sum
	rc=1
    fi
}

chips() {
    if usim tb_chips.v $W/chips.txt $W/chips.log; then
	grep '^[PF]' $W/chips.txt > $W/chips.sum
	cat $W/chips.sum
    else
	echo "FAIL: tb_chips.v does not compile (see $W/chips.log)" |
	    tee $W/chips.sum
    fi
    if cmp -s $W/chips.sum regress_chips.golden; then
	echo "CHIPS: as expected"
    else
	echo "CHIPS: differs from regress_chips.golden"
	diff regress_chips.golden $W/chips.sum
	rc=1
    fi
}

# the SCSI board by itself, with each kind of disk
sc() {
    [ -f $W/sc_test.img ] || python3 -c "
import random
random.seed(1185)
open('$W/sc_test.img', 'wb').write(
    bytes(random.getrandbits(8) for _ in range(1 << 20)))"
    : > $W/sc.sum
    for v in file sdhc sd; do
	case $v in
	file) d= ;;
	sdhc) d="sc_sd" ;;
	sd)   d="sc_sd sc_sd_v1" ;;
	esac
	{
	    for x in $d; do echo "\`define $x"; done
	    echo '`include "tb_sc.v"'
	} > $W/tb_sc_$v.v
	if usim $W/tb_sc_$v.v $W/sc_$v.txt $W/sc_$v.log; then
	    grep '^[PF][A-Z]*: ' $W/sc_$v.txt | tail -1 |
		sed "s/: sc/: sc with $v disk/"
	else
	    echo "FAIL: sc with $v disk does not compile (see $W/sc_$v.log)"
	fi | tee -a $W/sc.sum
    done
    if cmp -s $W/sc.sum regress_sc.golden; then
	echo "SC: as expected"
    else
	echo "SC: differs from regress_sc.golden"
	diff regress_sc.golden $W/sc.sum
	rc=1
    fi
}

# the MMU protection check, with a small test ROM on the whole board
prot() {
    {
	for x in rtl_cpu novideo scc_fast scc_noprint p2_quiet; do
	    echo "\`define $x"
	done
	echo '`define PROM_H "prot_rom_h.v"'
	echo '`define PROM_L "prot_rom_l.v"'
	echo '`include "tb_prot.v"'
    } > $W/tb_prot_w.v
    if usim $W/tb_prot_w.v $W/prot.txt $W/prot.log &&
	    grep -q '^PROT: PASS' $W/prot.txt; then
	echo "PROT: PASS"
    else
	echo "PROT: FAIL (see $W/prot.txt)"
	rc=1
    fi
}

# the disk for the SunOS boot: the miniroot in partition a with the
# boot block in front
sunos_disk() {
    [ -f $W/sunos_a.img ] && return 0
    T=../cpu/sim/sunos32/sunos_3.2_sun2
    if [ ! -f $T/tape1/06 ] || [ ! -f $T/tape2/06 ]; then
	echo "SUNOS: no tapes in $T; run: make -C ../cpu/sim fetch"
	return 1
    fi
    mkdir -p $W/mdec &&
	tar -xf $T/tape2/06 -C $W/mdec ./mdec/bootsd &&
	python3 ../cpu/sim/mkdisk.py $W/sunos_a.img $T/tape1/06 \
	    $W/mdec/mdec/bootsd
}

sunos() {
    sunos_disk || { rc=1; return; }
    DEFS="-Drtl_cpu -Dnovideo -Dscc_fast -Dscc_noprint -Dp2_quiet -Dscsi"
    DEFS="$DEFS -DP2_RAM_BYTES=2097152"
    [ -n "$SUNOS_SD" ] && DEFS="$DEFS -Dscsi_sd"
    [ -n "$SUNOS_ETHER" ] && DEFS="$DEFS -Dether"
    [ -n "$SUNOS_MAXMS" ] && DEFS="$DEFS -DMAXMS=$SUNOS_MAXMS"
    case $SIM in
    verilator)
	$VERILATOR_ROOT/bin/verilator --binary --timing \
	    --language 1364-2005 -Wno-fatal -Wno-lint -Wno-style \
	    -Wno-USEBEFOREDECL -Wno-UNOPTFLAT $DEFS --top-module tb \
	    -j 8 -O3 -CFLAGS -O2 -Mdir $W/vsunos tb_sunos.v \
	    > $W/build.sunos.log 2>&1 &&
	    $W/vsunos/Vtb > $W/sunos.log 2>&1
	;;
    iverilog)
	$IVERILOG -g2005 $DEFS -o $W/sunos.vvp tb_sunos.v \
	    > $W/build.sunos.log 2>&1 &&
	    $VVP $W/sunos.vvp > $W/sunos.log 2>&1
	;;
    cver)
	$CVER -q -l $W/cver.sunos.log \
	    `echo $DEFS | sed 's/-D/+define+/g'` tb_sunos.v \
	    > $W/sunos.log 2>&1
	;;
    esac
    grep -a '^CONSOLE: ' $W/sunos.log | sed 's/^CONSOLE: //'
    grep -a '^SUNOS: [0-9]' $W/sunos.log | tail -1
    if grep -aq '^SUNOS: PASS' $W/sunos.log; then
	grep -a '^SUNOS: PASS' $W/sunos.log
    else
	grep -a '^SUNOS: FAIL' $W/sunos.log ||
	    echo "SUNOS: FAIL, did not build or run (see $W/build.sunos.log)"
	rc=1
    fi
}

# boot1 sim: run the PROM boot under one simulator.  Leaves the console
# output in $W/serial.$sim.out and the log in $W/boot.$sim.log.
boot1() {
    sim=$1
    case $sim in
    verilator) O=OUT_VERILATOR ;;
    cver)      O=OUT_CVER ;;
    iverilog)  O=OUT_IVERILOG ;;
    *)  echo "simulator must be verilator, cver or iverilog"; exit 2 ;;
    esac
    DEFS="-Drtl_cpu -Dnovideo -Dscc_fast -Dscc_noprint -Dp2_quiet -DMAXMS=$MAXMS -D$O"
    rm -f $W/serial.$sim.out $W/boot.$sim.log
    case $sim in
    verilator)
	$VERILATOR_ROOT/bin/verilator --binary --timing \
	    --language 1364-2005 -Wno-fatal -Wno-lint -Wno-style \
	    -Wno-USEBEFOREDECL -Wno-UNOPTFLAT $DEFS --top-module tb \
	    -j 8 -O3 -CFLAGS -O2 -Mdir $W/vl tb_regress.v \
	    > $W/build.$sim.log 2>&1 &&
	    $W/vl/Vtb > $W/boot.$sim.log 2>&1
	;;
    iverilog)
	$IVERILOG -g2005 $DEFS -o $W/boot.vvp tb_regress.v \
	    > $W/build.$sim.log 2>&1 &&
	    $VVP $W/boot.vvp > $W/boot.$sim.log 2>&1
	;;
    cver)
	$CVER -q -l $W/cver.log `echo $DEFS | sed 's/-D/+define+/g'` \
	    tb_regress.v > $W/boot.$sim.log 2>&1
	;;
    esac
}

# verdict sim: print the result of a finished boot1
verdict() {
    sim=$1
    if [ ! -s $W/boot.$sim.log ]; then
	echo "BOOT: FAIL ($sim), did not build or run (see $W/build.$sim.log)"
	rc=1
	return
    fi
    grep -a '^REGRESS: [pF]' $W/boot.$sim.log
    if cmp -s $W/serial.$sim.out regress_serial.golden; then
	echo "BOOT: PASS ($sim), console output matches regress_serial.golden"
    else
	echo "BOOT: FAIL ($sim), console output differs:"
	diff regress_serial.golden $W/serial.$sim.out | head -20
	rc=1
    fi
}

boot() {
    boot1 $SIM
    verdict $SIM
}

# compare: the boot under all three simulators at once, then their
# results side by side.  The console output has to be the same in all
# three.  The LED codes, instruction counts and times are printed for
# each; where they differ the simulators disagree about the hardware,
# and that is worth looking into even when all three reach the prompt.
compare() {
    for s in verilator cver iverilog; do
	boot1 $s &
    done
    wait
    for s in verilator cver iverilog; do
	verdict $s
	grep -a '^REGRESS: leds' $W/boot.$s.log |
	    sed 's/^REGRESS: //' > $W/leds.$s
    done
    echo
    echo "LED code, instructions and time at each change:"
    for s in verilator cver iverilog; do
	echo "  $s:"
	sed 's/^/    /' $W/leds.$s
    done
    echo
    same=1
    for s in cver iverilog; do
	if ! cmp -s $W/leds.verilator $W/leds.$s; then
	    same=0
	    echo "COMPARE: $s and verilator differ in the LED timeline"
	fi
	if ! cmp -s $W/serial.verilator.out $W/serial.$s.out; then
	    same=0
	    echo "COMPARE: $s and verilator differ in the console output"
	    rc=1
	fi
    done
    [ $same = 1 ] && echo "COMPARE: all three simulators agree exactly"
}

# the Ethernet board and its 82586 by themselves (../i82586)
ie() {
    if IVERILOG="$IVERILOG" VVP="$VVP" CVER="$CVER" \
	    sh ../i82586/test.sh $UNITSIM > $W/ie.txt 2>&1; then
	echo "IE: PASS"
    else
	echo "IE: FAIL"
	cat $W/ie.txt
	rc=1
    fi
}

case $what in
pals) pals ;;
chips) chips ;;
sc) sc ;;
prot) prot ;;
ie) ie ;;
unit) pals; chips; sc; prot; ie ;;
sunos) sunos ;;
boot) boot ;;
compare) compare ;;
all)  pals; chips; sc; prot; ie; boot ;;
*)    echo "usage: regress.sh [pals|chips|sc|prot|ie|unit|boot|compare|sunos]"; exit 2 ;;
esac
exit $rc

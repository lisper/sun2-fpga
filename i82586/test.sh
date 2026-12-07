#!/bin/sh
# test.sh - run tb_ie.v, the board and the chip by themselves
#
#   ./test.sh [iverilog|cver|verilator|all]      (default iverilog)
#
# Each simulator runs it seven times: with the board's clock at 10 MHz
# and at 25 MHz, with the MII version of the chip behind a PHY model,
# with the RMII version at 10 and at 100 Mbit, and with the RGMII
# version in half and in full duplex.  Work files go to ./work.  IVERILOG, VVP, CVER and
# VERILATOR_ROOT may be set in the environment.
cd "$(dirname "$0")" || exit 2
: "${IVERILOG:=iverilog}"
: "${VVP:=vvp}"
: "${CVER:=/home/brad/verilog/gplcver-2.12a.src/bin/cver}"
: "${VERILATOR_ROOT:=/home/brad/verilog/verilator}"
export VERILATOR_ROOT
W=work
mkdir -p $W
rc=0

run() {     # simulator, name of the variant, define
    out=$W/$1_$2.txt
    d1= d2= d3=
    for x in $3; do
	case $1 in
	cver) d1="$d1 +define+$x" ;;
	*)    d1="$d1 -D$x" ;;
	esac
    done
    case $1 in
    iverilog)
	$IVERILOG -g2005 $d1 -o $W/tb_$2.vvp tb_ie.v > $W/$1_$2.log 2>&1 &&
	    $VVP $W/tb_$2.vvp > $out 2>&1
	;;
    cver)
	$CVER -q -l $W/cver_$2.log $d1 tb_ie.v > $out 2>&1
	;;
    verilator)
	$VERILATOR_ROOT/bin/verilator --binary --timing -Wno-fatal \
	    $d1 --top-module tb --Mdir $W/v_$2 tb_ie.v \
	    > $W/$1_$2.log 2>&1 && $W/v_$2/Vtb > $out 2>&1
	;;
    esac
    r=`grep '^[PF][A-Z]*: ie' $out 2>/dev/null | tail -1`
    echo "$1, $2: ${r:-FAIL: did not run (see $W)}"
    case $r in PASS*) ;; *) rc=1 ;; esac
}

for sim in `[ "${1:-iverilog}" = all ] && echo iverilog cver verilator || echo ${1:-iverilog}`; do
    run $sim 10MHz ""
    run $sim 25MHz ie_fastclk
    run $sim mii "ie_mii ie_duplex"
    run $sim rmii "ie_rmii ie_nocol ie_duplex"
    run $sim rmii100 "ie_rmii ie_100 ie_nocol ie_duplex"
    run $sim rgmii "ie_rgmii ie_nocol"
    run $sim rgmii_fdx "ie_rgmii ie_nocol ie_duplex ie_alwaysfdx"
done
exit $rc

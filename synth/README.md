# Synthesis

Everything that exists only to get the design into an FPGA, built with
free tools: Yosys, nextpnr (himbaechel, Gowin back end) and Apicula's
`gowin_pack`, from the OSS CAD Suite
(github.com/YosysHQ/oss-cad-suite-build), unpacked here in
`/home/brad/verilog/oss-cad-suite` (`OSS=` in the Makefile).
openFPGALoader, from the same suite, loads the board.

There is one design, a self test of the Ethernet board (`../i82586`),
for two boards:

- **Tang Primer 20K with its Dock** (GW2A-LV18PG256C8/I7; RTL8201F
  PHY, wired RMII).  Built with the free tools; most of this file is
  about it.
- **Tang Mega 138K with its Dock** (GW5AST-LV138PG484A; RTL8211F PHY,
  wired RGMII).  For Gowin's own tools; see "Tang Mega 138K" below.
  Not built yet: pins are missing.

    make            build/primer20k_ie.fs
    make load       into the FPGA (gone at power off)
    make flash      into the board's flash
    make sim        the design in simulation, pinged by a host
    make gatesim    the same on the synthesized netlist
    make ooc        fit and timing of the MII board alone, no bit stream

    make IP=10.0.0.9 MAC=02:00:00:00:00:09      other addresses
                    (default 192.168.1.86, 02:60:8c:53:32:01)

## The self test

    primer20k_ie.v      top level, LEDs, UART
    primer20k_ie.cst    pins
    mdio_setup.v        PHY reset and management
    ie_selftest.v       a stand-in for the Sun and its driver
    ../i82586/mie.v     the Sun Ethernet board (+define+ie_rmii), with
                        i82586_rmii.v and 64 KB of memory

`ie_selftest.v` drives the board over its Multibus pins as the SunOS
driver does: page map, SCP, ISCP and SCB, configure and address setup,
one receive descriptor with one buffer.  Then it answers ARP requests
and pings for its IP address, one frame at a time.  Nothing else: no
fragments, no IP options, and a frame that arrives while another is
being answered is lost.

`mdio_setup.v` holds the PHY in reset, looks for it on the management
bus, makes it offer 10 Mbit only (half and full duplex) and starts
auto-negotiation again; then it keeps reading the status and tells the
MAC whether the link is full duplex.  It uses only the registers every
PHY has.

What to expect on the board:

    LED 0     link
    LED 1     changes with every good frame received
    UART      115200 8N1 on the Dock's USB serial port: I when the
              receive unit is started, L / l when the link comes up or
              goes down, r for a frame received, A for an ARP reply
              sent, P for a ping answered

and `ping 192.168.1.86` from a machine on the same network gets
answers.

Result of the build:

    LUT4     4979 of 20736   24%
    DFF      1902 of 15552   12%
    BSRAM      33 of 46      71%   (64 KB and the page map)
    50 MHz clock (PHY)       72 MHz possible
    27 MHz clock             157 MHz possible

## What has been checked, and what has not

Checked, in simulation:

- `make sim`: the design from its sources, with an RMII PHY model, a
  management model and the host of `../i82586/ie_wire.h` on the cable.
  The PHY is found and set up, the link comes up, an ARP request and
  three pings are answered.
- `make gatesim`: the same on the netlist Yosys produced, and the
  board's own test bench (`../i82586/tb_ie.v`, 77 checks) on the
  synthesized board.  Both pass.

For the netlist two things had to be supplied (`sim/`):

- Yosys's Gowin cell library has the block RAM cells (SP, SPX9) as
  empty black boxes.  `sim/gowin_bsram_sim.v` gives them behaviour, from
  my reading of Gowin's block RAM guide.  So `gatesim` checks the logic
  around the RAMs; that Yosys and the packer use the RAMs the way the
  silicon works is taken on trust.
- The library's IOBUF assigns to its own input.  `sim/mkcells.py` puts
  that right in a copy.

Not checked, because I have no board:

- **Nothing has run on hardware.**
- **The pins.**  `primer20k_ie.cst` is from the tables in Sipeed's
  example repository, not from the Dock's schematic.  Their table
  gives F10, F14 and F16 (PHY reset, MDC, MDIO) to a camera and a USB
  PHY as well.  LED polarity is a guess (`LED_ON` in the top level),
  and so is the frequency of the oscillator on H11 (27 MHz assumed; it
  only sets the management clock and the reset times).
- **That the PHY drives the 50 MHz clock** on A9, as Sipeed's pin
  table says.  If the board expects the FPGA to supply it, there is no
  clock at all and nothing after the 'L' will happen (not even the 'L':
  the UART runs on that clock).
- **Timing.**  nextpnr was given 50 MHz and reports 72; there are no
  input or output delay constraints for the RMII pins.
- **Half duplex** with a real PHY.  RMII has no collision signal; the
  MAC defers to carrier and otherwise assumes it will not collide.
  With a switch the link will be full duplex and none of this matters.

## Tang Mega 138K

    make sim138     the design in simulation, pinged by a host
    make mega138k   build it with Gowin EDA: gw_sh mega138k_ie.tcl
                    (GOWIN=/path/to/IDE); refuses while pins are missing

    mega138k_ie.v       top level
    mega138k_ie.cst     pins: some known, the rest marked TODO
    mega138k_ie.sdc     clocks
    mega138k_ie.tcl     Gowin EDA project script
    mie_rgmii.v         ../i82586/mie.v with ie_rgmii defined

Why this board: 340 block RAMs, so the Ethernet board has its real
256 KB here (129 block RAMs) and can be the `ie0` that SunOS expects.
Why Gowin's tools: the free ones know the chip and synthesize the
design, but place and route stops with "no BELs remaining to implement
cell type 'BUFG'" as soon as there is a second clock.  I tried twice,
with made up pins; I did not look for a way round it.

The design is the Primer's with the RGMII version of the chip
(`../i82586/i82586_rgmii.v`) and one 50 MHz clock.  The RTL8211F is a
gigabit PHY and the MAC does 10 and 100 Mbit, so `mdio_setup.v` tells
it over MDIO to offer 10 Mbit only (nothing at 1000) before the link
comes up; link and duplex then come from the PHY's status on RGMII.

Checked: `make sim138` (RGMII PHY model, management model, host on the
cable): link up, ARP and three pings answered.  Yosys synthesizes it
for the GW5A family.  Nothing else: Gowin EDA has not seen it, and
`mega138k_ie.tcl` was written from memory of its Tcl commands.

Open, before it can be built:

- **Pins.**  Sipeed's `udp_rgmii_send` example gives the clock, reset
  and the RGMII transmit pins; it only sends.  The receive pins, MDC,
  MDIO, LEDs and the UART are not in anything I could read (the
  schematic is on Sipeed's download site).  They are `TODO_` names in
  the `.cst`.
- **"PHY_CLK" (V19).**  In the example's pin list without a direction.
  The top level drives it with 25 MHz, on the guess that the PHY takes
  its reference clock from the FPGA.  If the PHY has its own crystal
  and that pin is an output of the PHY, this has to come out.
- **The oscillator on V22** is taken to be 50 MHz (`CLK_HZ`).
- **Device version.**  B or C, depending on when the board was made;
  the script says B.
- **Which board.**  This is for the Mega 138K (PG484).  The 138K Pro
  (FPG676) has other pins, and Gowin's free "Education" edition does
  not support it, according to Sipeed.
- **In-band status.**  The MAC reads link and duplex from RXD between
  frames.  If the RTL8211F comes up with that switched off, they have
  to be taken from `mdio_setup.v` instead (it reads them too).
- **RGMII timing.**  At 10 Mbit the data is stable for 400 ns around
  each clock edge, so the PHY's delay settings do not matter; there
  are no I/O constraints.

## Other boards, and the rest of the Sun-2

`DEVICE`, `FAMILY` and `BOARD` in the Makefile and a `.cst` file are
what another Gowin board needs.  Two things to know:

- The Ethernet board's real memory is 256 KB, which is what SunOS's
  GENERIC kernel expects of `ie0`.  That is 128 block RAMs; a GW2A-18
  has 46.  The self test uses 64 KB (`MEMBITS = 16`).  For SunOS the
  memory has to move into external RAM, or the board has to be `ie1`
  (64 KB, at 0x8c000).
- For the whole Sun-2 the main memory has to be external as well.  The
  Tang Nano 20K has 8 MB of SDRAM in the FPGA's package, which is
  enough and easy to drive, but no Ethernet PHY.  The Primer 20K has
  the PHY and DDR3, which is harder with free tools.

# A 10 Mbit Ethernet MAC that SunOS takes for an Intel 82586

Two things are here:

- `i82586.v`: the MAC.  It keeps the 82586's memory structures and its
  serial interface, so a driver written for the chip runs unchanged.
- `i82586_mii.v`: the same MAC with an MII instead of the serial
  interface, for a modern nibble wide PHY such as the RTL8201F.
- `i82586_rmii.v`: ... and with RMII, which is how the RTL8201F on the
  Tang Primer 20K Dock is wired.  This is the one that has been
  synthesized; see "RMII" below and `../synth`.
- `mie.v`: the Sun-2 Multibus Ethernet board (SunOS "ie", the board
  with the 82586, its own 256 KB of memory and a page map) around it.

SunOS 3.2's own `ie` driver finds the board, brings the interface up
and answers ARP and ping through it (see "Tests").

    i82586.v        the chip: top level, resets, the two FIFOs
    i82586_ctl.v    everything that reads or writes memory: SCB,
                    command unit, receive unit
    i82586_tx.v     transmit side: preamble, CRC, deferring, collisions
    i82586_rx.v     receive side: start delimiter, CRC check
    i82586_fifo.v   16 entry FIFO between two clocks
    i82586_mii.v    the chip with an MII: top level
    i82586_tx_mii.v, i82586_rx_mii.v    its transmit and receive sides
    mii_phy_model.v a 10 Mbit MII PHY for simulation
    i82586_rmii.v   the chip with RMII (uses the two MII sides)
    rmii_phy_model.v    an RMII PHY for simulation, 10 or 100 Mbit
    i82586_rgmii.v  the chip with RGMII at 10/100 Mbit (the same again)
    rgmii_phy_model.v   an RGMII PHY for simulation, 10 Mbit
    mie.v           the Sun board: page map, memory, registers
    mb_ie_slot.v    the board in a Multibus slot of ../rtl/sun2_ttl.v
    tb_ie.v         test bench for mie.v by itself; test.sh runs it
    sim_ie.v        top level for the fast harness (../cpu/sim)
    ie_wire.h       the other end of the cable for that harness (C++)

## The chip

What it has of the 82586:

- Initialisation: after reset the first channel attention reads the SCP
  at fffff6 and the ISCP, clears the busy byte and sets CX and CNA.
- The SCB: acknowledge bits, CU start/resume/suspend/abort, RU
  start/resume/suspend/abort, reset; the command word is cleared when
  it has been taken; the interrupt follows the four status bits.
- Commands: NOP, IA setup, configure, MC setup, transmit, TDR, dump,
  diagnose, with the EL, S and I bits.
- Transmit: the 14 byte header from the command block or everything
  from the buffers (AL-LOC), any chain of buffers at even or odd
  addresses, preamble, CRC, deferring to carrier with the interframe
  spacing, collision, jam, backoff and retry; status with the number
  of collisions, deferred, heartbeat, too many collisions, underrun.
- Receive: address match (own, broadcast, multicast by a 64 bit hash,
  promiscuous), header into the frame descriptor or everything into
  the buffers, chained buffers of any size, CRC and alignment check,
  short frames, the four error counters behind the SCB, save bad
  frames, the EL and S bits, no resources.
- Configure: preamble length, AL-LOC, interframe spacing, slot time,
  retries, promiscuous, broadcast disable, no CRC insertion, minimum
  frame length, save bad frames.  The other fields are accepted and
  ignored.

What is different:

- **The processor side pins.**  The chip has an 8086 style multiplexed
  bus.  This has a plain one: `hold`/`hlda`, a 24 bit address, two byte
  enables, `m_rd`/`m_wr` that stay until `m_ack`.  It is a master only;
  channel attention and the interrupt are the only other signals, as
  on the chip.
- TDR always reports a good link.  Dump and diagnose report success and
  do nothing else.
- CU abort takes effect when the command in progress has finished.
- The multicast hash uses six bits of the CRC of the address; which six
  the chip uses I have not checked.  Software does not see the
  difference unless it relies on which wrong addresses get through.
- "No carrier sense" in the transmit status is set when carrier was
  never seen during the frame, and the frame still counts as sent.
- Only 6 byte addresses, CRC-32, NRZ.  No bit stuffing (HDLC), no
  Manchester encoding, no priorities, no 8 bit bus.
- Internal loopback (the configure bit) only makes the receiver listen
  to the chip's own frames; the loop itself has to be made outside, as
  `mie.v` does.
- The chip's 16 byte FIFOs are there, the FIFO limit is not: a frame
  starts as soon as its first byte is in the FIFO.

The receiver does not hear the chip's own frames (except in loopback).
My first version did, when carrier came up at the same moment as RTS\:
the SunOS driver then got its own broadcasts back.

### Clocks

Three clocks, all free running:

    clk    the control side and the memory bus.  The bit rate or more;
           tested at 10 and 25 MHz.
    txc    10 MHz from the encoder or PHY.  TXD and RTS\ change on its
           falling edge.
    rxc    10 MHz recovered clock.  RXD and CRS\ are sampled on its
           falling edge.  It has to keep running for a few periods
           after carrier has gone.

Data crosses between `clk` and the serial clocks only through the two
FIFOs (gray coded pointers) and one toggle with a status word that
holds still.  The configuration (preamble length, slot time and so on)
goes across without synchronisation: it only changes in a configure
command, when nothing is being sent.

The serial side is the 82586's: TXD, TXC\, RTS\, CTS\, RXD, RXC\, CRS\,
CDT\, half duplex.

### MII

`i82586_mii.v` is the same chip towards the processor and the memory
(the same `i82586_ctl.v` and FIFOs) with the PHY side a nibble wide:

    mii_tx_clk, mii_rx_clk   from the PHY, 2.5 MHz at 10 Mbit
    mii_txd[3:0], mii_tx_en  change on the rising edge of TX_CLK
    mii_rxd[3:0], mii_rx_dv, mii_rx_er   sampled on the rising edge of
                             RX_CLK
    mii_crs, mii_col         whenever the PHY likes; synchronised
    fdx                      the link is full duplex

The transmit and receive sides are written again for nibbles rather
than put behind a serial converter: a converter would need a 10 MHz
bit clock, and the PHY only gives 2.5.  The chip's times (interframe
spacing, slot time), which are in bit times, are divided by four.
RX_ER anywhere in a frame makes it a CRC error.

With `fdx` low it is the 82586's half duplex: defer to CRS, jam and
back off on COL, and do not listen to what the PHY shows of our own
frame.  With `fdx` high nothing is deferred to, COL is ignored and the
receiver listens while the chip sends; "no carrier" is not reported
(in full duplex a PHY shows CRS for received frames only).  The 82586
has no full duplex, so software knows nothing of this; `fdx` has to
come from the board: tied, or from the PHY's duplex indication.

What the PHY has to do by itself, because there is no MDIO here:
come up from its strap pins in MII mode (not RMII), at 10 Mbit.  At
100 Mbit the same logic would run on the PHY's 25 MHz clocks, but the
memory side would have to keep up with a byte every 80 ns, which the
board as it is does not (a chip cycle is three clocks of `clk`, and the
FIFOs hold 16 bytes); that is untried.  So the PHY should be strapped
or left to negotiate 10 Mbit only.  I have not checked the RTL8201F's
data sheet for how its straps select that.

`+define+ie_mii` makes `mie.v` the MII version of the board (the
pins change accordingly, plus `fdx`).

### RMII

`i82586_rmii.v`: one 50 MHz clock (`ref_clk`) for both directions,
`rmii_txd[1:0]`, `rmii_tx_en`, `rmii_rxd[1:0]`, `rmii_crs_dv`,
`rmii_rx_er`, and two inputs that have to come from the PHY's
management registers or its pins: `speed100` and `fdx`.

It is the MII version's transmit and receive sides running on
`ref_clk` with a clock enable once per nibble, and a little logic that
cuts nibbles into RMII's two bit pieces and puts them together again.
At 10 Mbit a piece stays for ten clocks.  On the receive side the first
01 after carrier sets the phase; a nibble counts if CRS_DV is up in its
second piece, which is how the end of a frame looks on RMII.

RMII has no collision signal.  In half duplex the chip defers to
carrier and never sees a collision, unless `COL_DETECT` is set, which
takes carrier during its own frame for one and is only right for a PHY
that does not show the MAC its own carrier.  With a switch the link is
full duplex anyway.

100 Mbit works in the test bench when `clk` is fast enough (55 MHz
there) for the memory side to keep up.  On the Sun's 10 MHz bus it
cannot.

### RGMII

`i82586_rgmii.v`, for a gigabit PHY such as the RTL8211F (Tang Mega
138K) run at 10 or 100 Mbit, where RGMII is MII with fewer wires:
nibbles on the rising edge of a 2.5 or 25 MHz clock, RX_CTL and TX_CTL
for RX_DV and TX_EN.  The receive side runs on the PHY's RXC.  The
transmit side runs on a clock of the board's (`gclk`, 50 MHz) with a
clock enable, and makes TXC from it, rising in the middle of each
nibble.  Link, speed and duplex are read from RXD between frames (the
PHY's in-band status) and come out as `link`, `speed100`, `speed1000`
and `fdx`.  At 1000 Mbit RGMII carries bytes on both clock edges and
this MAC cannot follow: the PHY has to be told not to offer it.
`+define+ie_rgmii` makes `mie.v` this version.

`+define+ie_rmii` makes `mie.v` the RMII version of the board.  With
one clock for everything the board's loopback needs no clock switch.
`LOOP_MUX = 0` takes the switch out of the other two versions for
synthesis: place and route found hold violations behind it, and with
it gone "no loopback" off simply means that nothing is heard.

## The board

`mie.v` is a Multibus slave only (the memory is on the board, the chip
never goes onto the Multibus).  Registers at 0x88000, the memory window
at 0xa0000, interrupt on INT3\: what SunOS's GENERIC kernel expects for
`ie0`.  The register layout is in the header of `mie.v`; it follows
`sunif/if_mie.h` of SunOS 3.2 and what the driver does with it.

- Page map: 1024 entries.  Both the processor (through the window) and
  the chip (address bits 19-10) go through it.  The "swab" bit swaps
  the bytes of a word on the Multibus side, so that a byte has the same
  address for the 68000 and for the chip.
- Memory: 256 KB as two byte wide RAMs with a registered read, one
  access at a time (the chip first).  A chip cycle takes three clocks.
- The address PROM does not take writes; the driver's probe depends on
  that.
- Not there: memory on the P2 bus (the page map bit and the enable bit
  are kept and ignored), parity.
- With "no loopback" off, the chip's serial side is turned round on the
  board and nothing reaches the wire.  That switches the chip's
  receive clock to the transmit clock with a multiplexer in front of a
  clock input, which an FPGA wants done with a clock buffer.

They lint clean under Verilator (`-Wall`, less the unused signal
warnings).  For synthesis see `../synth`.

## Tests

### The board by itself

    ./test.sh all          Icarus, cver and Verilator
    ../rtl/regress.sh ie   the same under one simulator, part of "unit"

`tb_ie.v` drives the board over its Multibus pins as the driver does
and plays the transceiver: the probe, the page map and the window with
and without swab, initialisation, a command list, a transmit from two
buffers (one at an odd address), receive into chained buffers, a frame
for another address, a bad CRC, dribble bits, broadcast, running out of
descriptors and of buffers, multicast before and after the setup, a
collision, deferring to carrier, promiscuous with the header in the
buffers, the reset command.  75 checks, with the board's clock at 10
and at 25 MHz, passing under all three simulators.

A third run is the MII version of the board with `mii_phy_model.v`
between it and the same wire: the same 75 checks (so collisions,
deferring and the PHY's echo of our own frame in half duplex as well)
and 6 more for full duplex, a frame sent while one comes in with
neither lost.  81 checks, passing under all three simulators.

Two more are the RMII version behind `rmii_phy_model.v`, at 10 and at
100 Mbit: 77 checks each (there is no collision to test), and two the
RGMII version behind `rgmii_phy_model.v` with the PHY reporting half
duplex (71 checks) and full duplex (77).  All seven runs pass under
all three simulators.

### SunOS, in the fast harness

    make -C ../cpu/sim ie          build obj_ie/Vsim_ie
    make -C ../cpu/sim sunos_ie    boot, ifconfig, ping
    make -C ../cpu/sim ie_mii sunos_ie_mii     the same, MII version

`../cpu/sim` gets the board next to the processor (`sim_ie.v`) and a
host at the other end of the cable (`ie_wire.h`): it decodes what the
board sends bit by bit, checks the CRC, answers ARP and ICMP echo, and
with `-ieping n` pings the Sun once it has heard from it.  `-iepcap
file` writes all frames to a pcap file.

The SunOS 3.2 miniroot boots, the kernel reports

    ie0 at mbmem 88000 pri 3

and at the shell prompt `/etc/ifconfig ie0 192.9.200.1 up` gives (the
times are machine time):

    [ie   21.952s ->  60 bytes 08:00:20:01:02:03 > ff:ff:ff:ff:ff:ff ARP request 192.9.200.1 -> 192.9.200.1]
    [ie   22.002s <-  60 bytes 02:60:8c:00:00:02 > ff:ff:ff:ff:ff:ff ARP request 192.9.200.2 -> 192.9.200.1]
    [ie   22.003s ->  60 bytes 08:00:20:01:02:03 > 02:60:8c:00:00:02 ARP reply 192.9.200.1 -> 192.9.200.2]
    [ie   22.013s <-  98 bytes 02:60:8c:00:00:02 > 08:00:20:01:02:03 IP proto 1 192.9.200.2 -> 192.9.200.1]
    [ie   22.016s ->  98 bytes 08:00:20:01:02:03 > 02:60:8c:00:00:02 IP proto 1 192.9.200.1 -> 192.9.200.2]
    [ie: echo reply 1 from 192.9.200.1, 56 bytes]

and so on for five echo requests, all answered with the data intact.
That is the driver's whole path: probe, page map, chip initialisation,
diagnose, configure, address setup, receive unit start, transmit with
copied buffers, receive, interrupts.

After that, with nothing more arriving, SunOS announces its address
again every 98 seconds (at 120.2 s, 218.6 s, 316.9 s, 415.3 s).  That
is the driver's watchdog (`iedog`), not a fault: every ten seconds it
looks whether a frame has come in during the last 90, and if not it
sets the chip up again.  The whole run: 11 frames from the Sun, none
bad, 6 to it, 5 of 5 echo replies.

The MII version (with the PHY model in front of the same cable) gives
the same exchange: 7 frames from the Sun, none bad, 5 of 5 echo
replies, in half duplex.

Getting there took one fix outside this directory.  The driver asks
the MMU for the page map entry of a buffer address to see whether the
buffer is in the board's memory, and the kernel reads a page map entry
by clearing only the low byte of the address.  The fast harness's MMU
answered 0 unless address bits 10-4 were 0 as well, so every buffer
looked as if it were somewhere else and the driver gave the chip
address 0 for it.  On the board only A3-A1 select the register (U322 to
U324 in `../rtl/sun2_ttl.v`); the harness does the same now.

### SunOS, on the TTL board model

    SUNOS_ETHER=1 ../rtl/regress.sh sunos

`+define+ether` puts the board into a Multibus slot of `sun2_ttl.v`
(`mb_ie_slot.v`), next to the SCSI board, with its interrupt on INT3\.
There is no cable in that simulation and nothing types `ifconfig`; it
shows that the PROM and the kernel still boot with the board on the
bus and that the kernel finds it.  (`+define+ie_mii` as well makes it
the MII version there.)

Result (Verilator, about two and a half hours): the boot PROM prints
"Probing Multibus: sd ie", the kernel "ie0 at mbmem 88000 pri 3", and
the boot reaches the shell prompt after 29.8 s of machine time, as it
does without the board.

One thing to look into: with the board present the kernel also reports
"bwone0 at mbmem c0000 pri 3", in the fast harness too.  There is no
such frame buffer; its probe lands in the Ethernet board's memory
window, which runs from 0xa0000 to 0xdffff here because the driver
maps 256 KB from the window's start.  Either a real machine with this
board shows the same line, or the real window is smaller or elsewhere
(the board says where through four bits of its control register,
`MEM_HI`).  I do not know which.  Like the INT2\ of the SCSI board,
INT3\ into the level 3 interrupt is my wiring, not read from the
schematic.

## Still open

- Synthesized for a Gowin GW2A-18 with free tools (`../synth`: a self
  test for the Tang Primer 20K Dock, 24% of the LUTs, 72 MHz), and the
  synthesized netlist passes the test bench.  Not run on a board yet.
- The serial side and the MII have only met the test benches' idea of
  a transceiver and of a PHY.  In particular whether an RTL8201F in 10
  Mbit half duplex shows the MAC its own frame, and what it does with
  CRS and COL then, is assumed, not read from its data sheet; the MAC
  copes with the echo being there or not.
- Full duplex has one test and SunOS has not been run with it.
- No MDIO, so no link status and no way to set the PHY up.
- Collisions are tested once, with one retry; the backoff's
  distribution and 16 collisions in a row are not.
- The driver has only been seen with small frames (ARP, ping).  Full
  size frames, frames spread over several buffers by the driver, and
  the receive unit running out of resources under load are covered by
  `tb_ie.v` only.

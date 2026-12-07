# MC68010 in Verilog

    m68010_core.v   the processor: instruction set, exceptions, a simple
                    synchronous bus
    m68010.v        the same with the real chip's asynchronous bus and
                    pins; same port list as rtl/m68010_cosim.v
    sim/            a Sun-2/120 around the core for Verilator: runs the
                    boot PROM and boots SunOS

Written from the M68000 User's Manual (9th ed., which covers the
MC68010) and the M68000 Family Programmer's Reference Manual.

## What is implemented

The whole MC68010 instruction set, including what the 68010 adds to the
68000: MOVEC (SFC, DFC, USP, VBR), MOVES, RTD, MOVE from CCR, privileged
MOVE from SR, the vector base register, the four word exception frame
with its format word, the 29 word bus error / address error frame
(format $8), the format error exception, and BKPT as an illegal
instruction.  Supervisor/user state with two stack pointers, trace,
STOP, RESET, interrupts with vectored, autovectored (VPA) and spurious
(BERR) acknowledge, level 7 as non-maskable.

## What is different from the chip

* **Bus error recovery restarts the instruction.**  The real 68010 saves
  its internal state in the format $8 frame and RTE continues in the
  middle of the instruction.  This core puts every register back to its
  value at the start of the instruction, stacks the frame with that
  instruction's address, and RTE of a format $8 frame just returns
  there.  The special status word, fault address, data buffers and
  instruction buffer in the frame are filled in; the internal words are
  zero and the RR bit is ignored.  A handler that fixes the fault and
  returns (demand paging) sees the same result; SunOS runs this way.
* It is a behavioural, multi-cycle design: not cycle accurate, no
  prefetch queue, no loop mode.
* Flags the manual leaves undefined (BCD overflow, CHK, a divide that
  overflows) follow the Musashi emulator's choices.
* m68010.v: no 6800 peripheral cycle (VPA only selects an autovector),
  TAS is two ordinary cycles, and one idle clock follows each bus cycle.
  HALT stops new bus cycles, and BERR with HALT reruns the cycle (the
  Sun-2 breaks Multibus deadlocks that way).

## Testing

**Against Musashi** (`sim/fuzz.cpp`, `make fuzz MUSASHI=...`).  One
random instruction at a time is run on the core and on the Musashi
68010 emulator from the same random registers and memory, and every
register and every byte written is compared, including exception
frames.  Tens of millions of instructions agree.  Not covered by the
comparison:

* STOP and RESET;
* anything that takes an address error (about one test in ten, since
  operand addresses are random): Musashi is built without address
  errors, so these are skipped;
* the N flag after NBCD, which is undefined (Musashi sets it for a zero
  result, the core clears it);
* MOVEC with 68020 control register codes and opcodes F620-F627:
  Musashi executes these whatever the CPU type, the core takes the
  illegal instruction and line 1111 exceptions the manual specifies.

The comparison found and fixed: illegal addressing modes not being
trapped, CMPI changing X, LINK A7 and UNLK A7, NBCD of an invalid BCD
digit, and the PC stacked by a format error.

**Bus error restart** (`fuzz -berr`).  Each instruction is run twice on
the core, once normally and once with a bus error on a random bus cycle
and a handler that only does RTE; both must end in the same state.
This found that a long word being updated in memory (ADD.L D0,(A0))
was left half written when its second word faulted, so that the rerun
read the wrong value; the core now puts the first word back before
taking the exception.  One case is still wrong: a long MOVE whose
destination overlaps its own source by two bytes
(MOVE.L -(A4),2(A4)), faulting on the second word of the write.

**Real software.**

* The unpatched Sun-2 boot PROM (media/sun2-multi-rev-R.bin), including
  its self test, to the monitor prompt;
* the SunOS 3.2 tape boot program;
* the SunOS 3.2 GENERIC kernel from the miniroot, to a single user
  shell, with commands run at the shell.  That exercises interrupts,
  system calls, user/supervisor switching, the kernel's bus error probes
  and demand paging through the restart described above.

## sim/: PROM and SunOS under Verilator

    cd sim
    make VERILATOR=...        build
    make prom                 run the PROM; Ctrl-E quits
    make fetch                get the SunOS 3.2 Sun-2 tapes (archive.org)
    make sunos                boot SunOS 3.2 to a "#" prompt

sun2_sim.cpp and sun2_dev.h model the rest of a Sun-2/120 at the level of
what each bus cycle does: MMU (contexts, segment and page maps, bus error
and enable registers, boot state), 4 MB of memory, PROM, IDPROM, the
console Z8530 (ttya on stdin/stdout), the Am9513 timer, a time of day
clock that does not run, and the Multibus "sc" SCSI board with a disk
(target 0) and a tape (target 4, one file per tape file).  They are
only as complete as the PROM and SunOS 3.2 needed.

"make sunos" needs sunos.img, which mkdisk.py makes: a labelled disk
with the tape's miniroot copied into partition b, as the standalone
"copy" program would leave it.  The PROM's auto-boot fails on the empty
partition a and drops to the monitor; the script then types

    >b st()
    Boot: sd(0,0,1)vmunix -as
    root device? sd0*

and leaves the console to you.  It takes about 2.5 billion clocks, five
minutes, most of it the PROM's self test and SCSI timeouts.  The
miniroot is the installation environment, so few commands are there.
The disk image is written to; make it again after an unclean stop
(a dirty miniroot panics with "ialloc: dup alloc").

    -fb     add a frame buffer, its control register and the keyboard
            SCC with a keyboard; the PROM then draws on the screen
    -fbdump file    the same, and write the screen as a PBM at the end
    -d      report SCSI commands, bus errors and device writes
    -t      trace every instruction;  -ta n  from clock n on
    -x "str" "text"   type text when the console has printed str

`make ie` builds the same machine with the Multibus Ethernet board of
`../i82586` (Verilog, next to the processor in the model) and a host at
the other end of the cable; `make sunos_ie` boots the miniroot, brings
`ie0` up and has that host ping it.  See `../i82586/README.md`.

    -ie             the Ethernet board
    -ieping n       ... and ping the Sun n times once it has been heard
    -iepcap file    ... and write all frames to a pcap file

The MMU's registers in control space are selected by A3-A1 alone.  The
model wanted A10-A4 to be 0 as well, and the kernel does not do it that
favour: it reads the page map entry of an address with only the low
byte cleared.  Nothing noticed until the Ethernet driver asked for the
entry of a buffer in the middle of a page.

Known gaps: the RESET instruction does not reset the board model, so a
reboot from SunOS ends in a double bus fault in the PROM; SunOS says
"no TOD clock"; no keyboard, video or second serial port.

## In the TTL model (../rtl)

    cd ../rtl
    iverilog -g2005 -Drtl_cpu -o tb_cpu.vvp tb_cpu.v && vvp tb_cpu.vvp
    cver +define+rtl_cpu tb_cpu.v

top_ttl.v instantiates m68010 when rtl_cpu is defined; tb_cpu.v runs the
(patched) PROM on it, at about 1000 instructions a second under Icarus.
`+define+TRACE` prints every instruction, `+define+MAXNS=n` sets the
length of the run, `+define+NOBERR` makes the CPU ignore BERR as
m68010_cosim.v does.

Running a processor with real bus timing showed three faults in the
board model, which m68010_cosim.v had hidden (it takes an unknown DTACK
as asserted, ignores BERR, and reads data late):

* ttl_74F251.v had its select inputs in the wrong order (ttl_74F151.v
  has them right), and went unknown when a select input that did not
  matter was unknown.  DTACK comes from this part.
* ttl_2168_sram.v stored the data pins as they were when WE fell, not
  as they were while WE was low.  The CPU drives write data in S3,
  after R/W, so the segment and page maps were written with stale data
  and every later lookup came back "not valid".
* p2_ram.v registered its read data, so it reached the bus one cycle
  after the processor had latched it.

ttl_Z8530.v is now a working SCC (it was a stub that never drove the
bus): registers, both channels with transmitter, receiver and baud rate
generator, and interrupts, to the extent an asynchronous console needs;
its header lists what is and is not there.  What channel A sends is
printed.  tb_scc.v is its unit test.  `+define+scc_fast` shortens the
bit time to 16 clocks.

p2_video.v is the Sun-2 monochrome frame buffer (it was a stub around a
RAM that was never read correctly): 1152 x 900 at 0x700000-0x71ffff,
the video control register at 0x781800, copy mode, the vertical retrace
interrupt, and a scan-out with sync, blank and video outputs on a pixel
clock.  p2_intf.v decoded only the first 64K of the frame buffer; it
now decodes all 128K and passes the video pins up.  sun2_ttl.v ties
the pixel clock off, so in the board simulation there is no scan-out
(it would take 1.4 million pixel clocks a frame) and no retrace
interrupt; `+define+SCREEN` makes tb_cpu.v write the frame
buffer to screen.pbm when it stops.  tb_video.v is the unit test and
checks a whole scanned frame against memory.

p2_kb.v is the keyboard and mouse SCC at 0x780000 (it was empty): a
ttl_Z8530 on the P2 bus with sun2_kbd.v, a Sun-2 keyboard that answers
the reset command and sends key codes, on channel A.  With it and the
frame buffer present the PROM uses the screen as its console instead of
the serial port.  tb_kb.v is the unit test.

Interrupts: sun2_ttl.v now takes kb_irq from p2_intf.v into level 6
with the console SCC, and the frame buffer's retrace interrupt into
level 4.  INT6- had two continuous assignments (the SCC, and timer
outputs 2 to 4); they are now one.  The timer terms are as they were,
though on a Sun-2 the timer's level 7 and level 5 outputs are the ones
that interrupt.

p2_ram.v drove the P2 data bus on every read, whatever the address
(ffff outside its 512K), which fought with the frame buffer and the
keyboard SCC; it now answers only for addresses that are memory.  With
that fixed the PROM finds the video board in the TTL simulation, turns
video on, resets the keyboard and draws its banner in the frame buffer.

p2_ram.v treated a byte write as a read (it wanted both write strobes);
either strobe now makes the access a write.

## Regression tests for the TTL model

`rtl/regress.sh` runs six tests (`./regress.sh`, or `pals`, `chips`,
`sc`, `prot`, `ie`, `unit`, `boot` for one of them), and `./regress.sh sunos` boots
SunOS (see "SCSI" below):

- **PAL vectors.**  Each `.pal` file ends with the designer's FUNCTION
  TABLE.  `rtl/paltest.py` turns it into a testbench for the Verilog
  model of that PAL.  All seven PALs pass (1371 checks from 198
  vectors).  `regress_pals.golden` holds the expected result.
- **Part models.**  `rtl/tb_chips.v` checks the 74LS534, 74LS393,
  74LS533 and 74F74 models against their data sheets
  (`regress_chips.golden`).
- **SCSI board.**  `rtl/tb_sc.v`, see "SCSI" below (`regress_sc.golden`).
- **Page protection.**  `rtl/tb_prot.v`, see "What the CPU board
  needed" below.
- **Ethernet board.**  `i82586/tb_ie.v`, see `../i82586/README.md`.
- **PROM boot.**  `rtl/tb_regress.v` runs the boot PROM on the Verilog
  68010 until the monitor prompt appears on the console SCC and writes
  what was printed to `regress_serial.out`, which has to match
  `regress_serial.golden`.  It is built without the video board
  (`+define+novideo`) so that the PROM uses the serial console.  Under
  Verilator this takes about 2 minutes; `SIM=cver ./regress.sh boot`
  runs it under cver (about 12 minutes).

The PAL and part tests run under Icarus by default and under cver with
`UNITSIM=cver`.  The boot needs Verilator 5 (`VERILATOR_ROOT`) with
`--timing`, or cver (`CVER`, the 32 bit build).

Run the boot under both.  They catch different things:

- Verilator has no unknown value, so a net that a four state simulator
  shows as X (and that `=== 1'b0` tests then quietly treat as inactive)
  becomes a real 0 or 1.  That is how the bus request from the broken
  DVMA PAL showed up.
- cver has unknowns and does not collapse ports.  `cpu/m68010.v` had
  BGACK\ declared as an output and read it; inside the module that net
  only ever saw the module's own (absent) driver, so the 68010 left
  the bus grant state while the refresh cycle was still running and
  the two fought over AS\.  Verilator resolved the fight silently and
  the PROM still booted; under cver AS\ went to X and the CPU never
  started.  BGACK\ is now an input.

### Fixes made against the schematics (800-1185-01)

Each was applied on its own and followed by the whole regression.

| # | Fix |
|---|-----|
| 1 | `ttl_74LS534`: outputs invert (U412, bus error register) |
| 2 | `ttl_74LS393`: counts on the falling edge (U209: C200, C400, timeout) |
| 3 | `ttl_74LS633` (really the 74LS533): transparent latch, inverting |
| 4 | P.HALT\ and P.RESET\ are open collector: P.HALT\ = XHALT\ and INIT\ |
| 5 | Timer OUT2 to OUT5 interrupt at level 5, not 6 |
| 6 | U309, U310 write enable is WR.PMAP1L\ |
| 7 | U205 (C.S7) D input is C.S5 |
| 8 | Timer and SCC are clocked by C200 |
| 9 | U502: P2.REFR\ comes from REN\ |
| 10 | U201b (C.S3) is reset by AS itself; the 50 ns delayed copy is gone |
| 11 | Misspelt Multibus nets (`P1_A12_N`, `P_A191`, `P1_AC_n`, `P1_NHEN_n`, `MROC_n`, `P1_WRDC_n`); U700 outputs are P1.A0\ to P1.A7\; pull-ups on the open bus lines |
| 12 | P1.BCLK\ is C100, so BCLK is C100\ |
| 13 | U212 (DVMA decoder PAL) rewritten from its listing |
| 14 | U213 (DVMA controller PAL) rewritten; its XEN\ and REN\ outputs connected (refresh and DVMA were disabled); P.BACK\ connected to the 68010's BGACK\ |
| 15 | U211 (timer controller PAL) rewritten, with the real reset and watchdog equation |
| 16 | U718 (Multibus arbiter PAL) rewritten; outputs were on the wrong pins |
| 17 | U105b set and reset tied high |
| 18 | U316 (statistics bit PAL) rewritten and clocked; type inputs on the right pins; U313 gate so that the accessed and modified bits are written back in C.S6 |
| 19 | U415 (I/O acknowledge PAL) rewritten; clocks on the rising edge of C100\ |
| 20 | U602 (DCP control PAL) rewritten; clocked by C100\ |
| 21 | U706 (Multibus address in, low byte, and P.FC2) added; FC0 to FC2 pulled up and released by the 68010 on a bus grant |

In the PALs the main error was the same everywhere: the PALASM `+`
(OR) had been carried over as a Verilog `+`, which on one-bit operands
is an exclusive OR.

The function tables in `u213.pal`, `u316.pal`, `u415.pal` and
`u602.pal` had typing errors (wrong levels, two missing rows, one
column heading in the wrong order).  They were corrected from the
listings printed in the manual.

Order mattered in two places.  Tying U105b's set and reset high (17)
first made the PROM hang at "Probing Multibus", because it let the
Multibus cycle reach U212, whose hold term oscillated as an XOR; and
U213 could not be fixed before U212 for the same reason.

### Timer

`ttl_am9513.v` used to keep its outputs at 0, so there were no timer
interrupts and, with the video board present, the PROM waited for ever
for the level 7 tick (at `ef0844`).  It is now a register level model
like the one in `sim/sun2_dev.h`.  With it the PROM comes up on the
frame buffer and keyboard and reaches its prompt: `rtl/screen.png` is
the frame buffer after 3 s (`tb_cpu.v` with `+define+SCREEN`, about
7 minutes under Verilator).  The old model is not kept.

### Still open

- U514's reset (C.S5\ or C.S6\) cannot be read from the scan.
- `m68010_cosim.v` and `m68010_model.v` drive BGACK\, which is an input
  on a 68010; the board now drives that net from P.BACK\.

## SCSI: the "sc" Multibus board, with the disk built in

The Sun-2 SCSI board is a host adapter: registers that show the SCSI
bus almost signal for signal, and a DMA engine that moves the data
phase to and from memory through the CPU board's DVMA window.
`rtl/sc_core.v` keeps the registers and the DMA engine and replaces the
SCSI bus by the target itself: one disk, id 0, whose 512 byte sectors
come from a block device behind a small interface (read or write one
sector, a shared sector buffer).  There are two block devices:

    sc_disk_sim.v   a file.  Simulation only.  Reads come from the image,
                    writes are kept in memory, so the image never changes.
    sd_spi.v        an SD card in SPI mode (CS, SCK, MOSI, MISO): the
                    initialisation (CMD0, CMD8, ACMD41, CMD58, CMD16),
                    then CMD17 and CMD24 per sector.  SDHC and byte
                    addressed cards.  The disk image goes onto the card
                    raw (dd), or behind LBA_OFFSET sectors.

`sc_core.v` and `sd_spi.v` are meant for the FPGA: one clock, no
tri-states inside (the Multibus signals are split into in, out and
enable), the sector buffer is a 512 byte RAM.  They lint clean under
Verilator; they have not been through a synthesis tool yet.
`sd_card_model.v` is an SD card for simulation.

The register behaviour is that of `sim/sun2_dev.h` (struct Sc), which
the PROM and SunOS 3.2 already ran on: select, the command bytes
through cmd_stat, data by DMA (words in word mode, bytes otherwise) or
by hand through the data register, status, message, interrupt request.
Commands: test unit ready, rezero, request sense, format, read, write,
seek, mode select/sense, start/stop; anything else is a check condition
with sense 20, another LUN one with sense 25.  No tape.

`rtl/mb_sc_slot.v` puts the board in a Multibus slot of `sun2_ttl.v`
(`+define+scsi`, and `+define+scsi_sd` for the SD card with its model
instead of the file).

### Tests

- `./regress.sh sc`: `tb_sc.v` drives the board over its Multibus pins
  as the PROM's driver does, with a memory that answers the DMA cycles
  like the DVMA window (bytes swapped as the CPU board swaps them).
  Word and byte DMA reads, to even and odd addresses, writes and read
  back, a read through the data register, request sense, the
  interrupt, a DMA cycle that times out.  22 checks, the same with the
  file, an SDHC card and a byte addressed card, under Icarus, cver and
  Verilator.
- `./regress.sh sunos`: `tb_sunos.v`, the whole TTL board with the SCSI
  board.  The PROM probes the Multibus, finds "sd", boots
  `sd(0,0,0)` by itself (boot block, `/boot`, `/vmunix`) and SunOS 3.2
  comes up on the serial console.  `SUNOS_SD=1` does it through
  `sd_spi.v`.  The disk is `sim/mkdisk.py disk miniroot bootsd`: the
  miniroot in partition a with `usr/mdec/bootsd` in front
  (`make -C sim autoboot` boots the same disk in the fast harness).
  Verilator only; this is hours of simulation.

  Results, 2 MB of memory, all three to the single user `#` prompt
  (the miniroot has no `/etc/fstab`, so that is as far as it goes; the
  fast harness ends the same way):

      file disk, serial console   prompt at 29.8 s machine time
      SD card, serial console     prompt at 31.4 s
      file disk, video console    `rtl/screen_sunos.png`

  2240 sectors read, 308 written, 130 SCSI interrupts.  About two and
  a half hours of wall time each.

### What the CPU board needed

The board had never completed a Multibus cycle: BPRN\ was tied off, so
the PROM's probes all ended in the bus time out.  With a board that
answers, these came up:

- **J700 5-6**: P1.BPRN\ grounded, the CPU has priority.
- **U712-U714**, the Multibus data buffers, were commented out; they
  are in, with the Multibus data lines pulled up.  (U212 pin 23 is
  P1TOP\, it was spelled P1IOP\.)
- **74F74 with preset and clear both low.**  U709b has its clear tied
  to its own Q: preset by SYSB\ gives BEN\ = 1, a clocked 0 then holds
  itself until the next preset.  The model gave clear priority, so
  BEN\ was stuck at 0, the commands reached the Multibus before the
  bus was owned, and U212 took the CPU's own MRDC\ for a DVMA request:
  deadlock, rerun, deadlock, until a rerun happened to coincide with
  the watchdog sample in U211 and the board reset itself.  The 74F74
  model now has both outputs high in that state and lets the input
  released last decide.  Getting it to settle in all three simulators
  took three tries (U201b has its preset tied to its own Q\): the
  second version passed Icarus and hung cver.  `tb_chips.v` checks all
  of this.
- **BERR\ with HALT\** reruns the bus cycle in `m68010.v`.  The PROM
  polls the SCSI board's control register while the board's DMA is
  running, so the CPU and the board want the Multibus at the same time
  all the time; U213 resolves it with a rerun.
- **Multibus INT2\** is ORed into the level 2 interrupt (the kernel
  configures "sc0 at mbmem 80000 pri 2").  This one is not from the
  schematic; check it.
- `p2_ram.v`: the memory size is `P2_RAM_BYTES` (512 KB by default,
  which SunOS does not fit in; the SunOS test uses 2 MB), and
  `+define+p2_quiet` drops the message per access.

Getting from the kernel's banner to `/etc/init` took three more:

- **RXDA** (the console's receive data) had no driver.  A four state
  simulator reads that as z; Verilator reads 0, which to the SCC is a
  break that never ends, and SunOS sat in the receive interrupt from
  the moment it opened the console.  It is a `tri1` now, an idle
  line, and a test bench can drive it to type.
- **A late bus error** in `m68010.v`.  For a page that is valid but
  protected the board gives DTACK\ and BERR\ together (DTACK\ comes
  from C.S5 whatever the protection says, BERR\ a little later), and
  the 68010 takes a bus error that arrives up to a clock after DTACK\.
  The wrapper looked at DTACK\ first and finished the cycle normally.
  SunOS builds the first user stack by writing to an address it has
  not given write access yet and growing the stack in the fault; with
  no fault the writes went nowhere and the kernel stopped with "Can't
  invoke /etc/init, error 63", "panic: icode".
- **74F74, releasing clear.**  The model updated its state on the
  rising edge of the clear input, one delta after the output had
  already stopped being forced, so Q showed its old value for an
  instant.  On U105 that is a pulse on C.S6 at the start of every
  memory cycle, and C.S6 is what writes the accessed and modified
  bits back into the page map (U316): under cver the bits came back
  as garbage, including the page type.  The state is now set on the
  falling edge as well, before the release.

`./regress.sh prot` (`tb_prot.v`, part of `unit`) is the test for the
second and third: a small ROM in place of the boot PROM (`PROM_H` and
`PROM_L` name the files `ttl_27256_h.v` and `ttl_27256_l.v` include)
maps a page, writes to it, takes the permissions away and writes again
as user and as supervisor.  The first write has to reach the memory,
the other two have to end in a bus error and must not.  It passes
under Icarus, cver and Verilator.

## Ethernet

`../i82586` has a 10 Mbit MAC that looks like the Intel 82586 to
software and the Sun Multibus Ethernet board around it, with the
82586's serial interface or with an MII for a PHY such as the
RTL8201F.  SunOS 3.2's `ie` driver runs on both in the fast harness
(ARP and ping); on the TTL board model the board sits in a Multibus
slot with `+define+ether`.  See `../i82586/README.md`.

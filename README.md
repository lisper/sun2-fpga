# sun2-fpga
This was originally an fpga implementation of sun-2 workstation using a real 68010 chip.
But now claude is good enough that I had it implement an actual 68010.

The origin al idea is to implement everything *except* the 68010 cpu in an FPGA.  Then create a PCB with
the FPGA and a socket for the 68010.

Claude also generated an SCC chip, a timer chip and a SCSI interface which uses a microSD card as the backing
store.

It boots SunOS 3.2 in simulation.  Currently simulated with cver, icarus and verilator.  As well as a simple
behavioral simulation.

I'll figure out ethernet next, and put it in a Tang Nano 9K I think.




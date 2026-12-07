// gowin_bsram_sim.v - behaviour for the two Gowin block RAM cells this
// design is mapped to
//
// Yosys's cell library (share/yosys/gowin/cells_sim.v) has SP and SPX9
// as empty black boxes, so a synthesized netlist cannot be simulated
// with it alone.  These models follow my reading of Gowin's block RAM
// guide, for the modes Yosys uses here:
//
//   BIT_WIDTH w: the word is picked by the upper bits of AD (AD[13:n],
//   2**n the next power of two at or above w); in the 16/18 bit modes
//   AD[1:0] are byte write enables, in the 32/36 bit modes AD[3:0]
//   an access needs CE and BLKSEL = BLK_SEL
//   READ_MODE 0: the data appears after the clock edge, no second
//   register
//   WRITE_MODE 0: a write leaves DO alone; 1: DO shows what is
//   written; 2: DO shows what was there before
//   RESET clears DO (not the memory)
//
// The INIT_RAM_xx parameters are accepted and not used: the memories
// here start empty.  This is a check of the logic around the RAMs, not
// of how Yosys maps onto them.

module SP (DO, DI, BLKSEL, AD, WRE, CLK, CE, OCE, RESET);
    parameter READ_MODE = 1'b0;
    parameter WRITE_MODE = 2'b00;
    parameter BIT_WIDTH = 32;
    parameter BLK_SEL = 3'b000;
    parameter RESET_MODE = "SYNC";
    parameter INIT_RAM_00 = 256'h0; parameter INIT_RAM_01 = 256'h0;
    parameter INIT_RAM_02 = 256'h0; parameter INIT_RAM_03 = 256'h0;
    parameter INIT_RAM_04 = 256'h0; parameter INIT_RAM_05 = 256'h0;
    parameter INIT_RAM_06 = 256'h0; parameter INIT_RAM_07 = 256'h0;
    parameter INIT_RAM_08 = 256'h0; parameter INIT_RAM_09 = 256'h0;
    parameter INIT_RAM_0A = 256'h0; parameter INIT_RAM_0B = 256'h0;
    parameter INIT_RAM_0C = 256'h0; parameter INIT_RAM_0D = 256'h0;
    parameter INIT_RAM_0E = 256'h0; parameter INIT_RAM_0F = 256'h0;
    parameter INIT_RAM_10 = 256'h0; parameter INIT_RAM_11 = 256'h0;
    parameter INIT_RAM_12 = 256'h0; parameter INIT_RAM_13 = 256'h0;
    parameter INIT_RAM_14 = 256'h0; parameter INIT_RAM_15 = 256'h0;
    parameter INIT_RAM_16 = 256'h0; parameter INIT_RAM_17 = 256'h0;
    parameter INIT_RAM_18 = 256'h0; parameter INIT_RAM_19 = 256'h0;
    parameter INIT_RAM_1A = 256'h0; parameter INIT_RAM_1B = 256'h0;
    parameter INIT_RAM_1C = 256'h0; parameter INIT_RAM_1D = 256'h0;
    parameter INIT_RAM_1E = 256'h0; parameter INIT_RAM_1F = 256'h0;
    parameter INIT_RAM_20 = 256'h0; parameter INIT_RAM_21 = 256'h0;
    parameter INIT_RAM_22 = 256'h0; parameter INIT_RAM_23 = 256'h0;
    parameter INIT_RAM_24 = 256'h0; parameter INIT_RAM_25 = 256'h0;
    parameter INIT_RAM_26 = 256'h0; parameter INIT_RAM_27 = 256'h0;
    parameter INIT_RAM_28 = 256'h0; parameter INIT_RAM_29 = 256'h0;
    parameter INIT_RAM_2A = 256'h0; parameter INIT_RAM_2B = 256'h0;
    parameter INIT_RAM_2C = 256'h0; parameter INIT_RAM_2D = 256'h0;
    parameter INIT_RAM_2E = 256'h0; parameter INIT_RAM_2F = 256'h0;
    parameter INIT_RAM_30 = 256'h0; parameter INIT_RAM_31 = 256'h0;
    parameter INIT_RAM_32 = 256'h0; parameter INIT_RAM_33 = 256'h0;
    parameter INIT_RAM_34 = 256'h0; parameter INIT_RAM_35 = 256'h0;
    parameter INIT_RAM_36 = 256'h0; parameter INIT_RAM_37 = 256'h0;
    parameter INIT_RAM_38 = 256'h0; parameter INIT_RAM_39 = 256'h0;
    parameter INIT_RAM_3A = 256'h0; parameter INIT_RAM_3B = 256'h0;
    parameter INIT_RAM_3C = 256'h0; parameter INIT_RAM_3D = 256'h0;
    parameter INIT_RAM_3E = 256'h0; parameter INIT_RAM_3F = 256'h0;

    output reg [31:0] DO;
    input  [31:0] DI;
    input  [2:0]  BLKSEL;
    input  [13:0] AD;
    input         WRE, CLK, CE, OCE, RESET;

    reg  mem [0:16383];
    integer i, base;
    reg  [31:0] old;
    initial begin
        DO = 0;
        for (i = 0; i < 16384; i = i + 1) mem[i] = 1'b0;
    end

    always @(posedge CLK)
        if (RESET)
            DO <= 0;
        else if (CE && BLKSEL == BLK_SEL) begin
            base = (BIT_WIDTH == 32) ? {AD[13:5], 5'd0} :
                   (BIT_WIDTH == 16) ? {AD[13:4], 4'd0} :
                   (BIT_WIDTH == 8)  ? {AD[13:3], 3'd0} :
                   (BIT_WIDTH == 4)  ? {AD[13:2], 2'd0} :
                   (BIT_WIDTH == 2)  ? {AD[13:1], 1'd0} : AD;
            old = 0;
            for (i = 0; i < BIT_WIDTH; i = i + 1)
                old[i] = mem[base + i];
            if (WRE) begin
                for (i = 0; i < BIT_WIDTH; i = i + 1)
                    if (BIT_WIDTH < 16 || AD[i / 8])
                        mem[base + i] = DI[i];
                if (WRITE_MODE == 1) begin
                    for (i = 0; i < BIT_WIDTH; i = i + 1)
                        old[i] = mem[base + i];
                    DO <= old;
                end
                else if (WRITE_MODE == 2)
                    DO <= old;
            end
            else
                DO <= old;
        end
endmodule

module SPX9 (DO, DI, BLKSEL, AD, WRE, CLK, CE, OCE, RESET);
    parameter READ_MODE = 1'b0;
    parameter WRITE_MODE = 2'b00;
    parameter BIT_WIDTH = 36;
    parameter BLK_SEL = 3'b000;
    parameter RESET_MODE = "SYNC";
    parameter INIT_RAM_00 = 288'h0; parameter INIT_RAM_01 = 288'h0;
    parameter INIT_RAM_02 = 288'h0; parameter INIT_RAM_03 = 288'h0;
    parameter INIT_RAM_04 = 288'h0; parameter INIT_RAM_05 = 288'h0;
    parameter INIT_RAM_06 = 288'h0; parameter INIT_RAM_07 = 288'h0;
    parameter INIT_RAM_08 = 288'h0; parameter INIT_RAM_09 = 288'h0;
    parameter INIT_RAM_0A = 288'h0; parameter INIT_RAM_0B = 288'h0;
    parameter INIT_RAM_0C = 288'h0; parameter INIT_RAM_0D = 288'h0;
    parameter INIT_RAM_0E = 288'h0; parameter INIT_RAM_0F = 288'h0;
    parameter INIT_RAM_10 = 288'h0; parameter INIT_RAM_11 = 288'h0;
    parameter INIT_RAM_12 = 288'h0; parameter INIT_RAM_13 = 288'h0;
    parameter INIT_RAM_14 = 288'h0; parameter INIT_RAM_15 = 288'h0;
    parameter INIT_RAM_16 = 288'h0; parameter INIT_RAM_17 = 288'h0;
    parameter INIT_RAM_18 = 288'h0; parameter INIT_RAM_19 = 288'h0;
    parameter INIT_RAM_1A = 288'h0; parameter INIT_RAM_1B = 288'h0;
    parameter INIT_RAM_1C = 288'h0; parameter INIT_RAM_1D = 288'h0;
    parameter INIT_RAM_1E = 288'h0; parameter INIT_RAM_1F = 288'h0;
    parameter INIT_RAM_20 = 288'h0; parameter INIT_RAM_21 = 288'h0;
    parameter INIT_RAM_22 = 288'h0; parameter INIT_RAM_23 = 288'h0;
    parameter INIT_RAM_24 = 288'h0; parameter INIT_RAM_25 = 288'h0;
    parameter INIT_RAM_26 = 288'h0; parameter INIT_RAM_27 = 288'h0;
    parameter INIT_RAM_28 = 288'h0; parameter INIT_RAM_29 = 288'h0;
    parameter INIT_RAM_2A = 288'h0; parameter INIT_RAM_2B = 288'h0;
    parameter INIT_RAM_2C = 288'h0; parameter INIT_RAM_2D = 288'h0;
    parameter INIT_RAM_2E = 288'h0; parameter INIT_RAM_2F = 288'h0;
    parameter INIT_RAM_30 = 288'h0; parameter INIT_RAM_31 = 288'h0;
    parameter INIT_RAM_32 = 288'h0; parameter INIT_RAM_33 = 288'h0;
    parameter INIT_RAM_34 = 288'h0; parameter INIT_RAM_35 = 288'h0;
    parameter INIT_RAM_36 = 288'h0; parameter INIT_RAM_37 = 288'h0;
    parameter INIT_RAM_38 = 288'h0; parameter INIT_RAM_39 = 288'h0;
    parameter INIT_RAM_3A = 288'h0; parameter INIT_RAM_3B = 288'h0;
    parameter INIT_RAM_3C = 288'h0; parameter INIT_RAM_3D = 288'h0;
    parameter INIT_RAM_3E = 288'h0; parameter INIT_RAM_3F = 288'h0;

    output reg [35:0] DO;
    input  [35:0] DI;
    input  [2:0]  BLKSEL;
    input  [13:0] AD;
    input         WRE, CLK, CE, OCE, RESET;

    reg  mem [0:18431];
    integer i, base;
    reg  [35:0] old;
    initial begin
        DO = 0;
        for (i = 0; i < 18432; i = i + 1) mem[i] = 1'b0;
    end

    always @(posedge CLK)
        if (RESET)
            DO <= 0;
        else if (CE && BLKSEL == BLK_SEL) begin
            base = (BIT_WIDTH == 36) ? AD[13:5] * 36 :
                   (BIT_WIDTH == 18) ? AD[13:4] * 18 : AD[13:3] * 9;
            old = 0;
            for (i = 0; i < BIT_WIDTH; i = i + 1)
                old[i] = mem[base + i];
            if (WRE) begin
                for (i = 0; i < BIT_WIDTH; i = i + 1)
                    if (BIT_WIDTH < 18 || AD[i / 9])
                        mem[base + i] = DI[i];
                if (WRITE_MODE == 1) begin
                    for (i = 0; i < BIT_WIDTH; i = i + 1)
                        old[i] = mem[base + i];
                    DO <= old;
                end
                else if (WRITE_MODE == 2)
                    DO <= old;
            end
            else
                DO <= old;
        end
endmodule

// i82586_fifo.v - a 16 entry FIFO between two clocks
//
// Gray coded pointers, each synchronised into the other clock with two
// flip-flops.  winc is ignored when full, rinc when empty.  rdata is
// the entry at the read pointer and is valid whenever rempty is 0.
// full and empty are registered: after an edge with winc (rinc) set
// they are right for the next edge.

module i82586_fifo #(parameter W = 10) (
    input              wclk,
    input              wrst,
    input              winc,
    input  [W-1:0]     wdata,
    output reg         wfull,

    input              rclk,
    input              rrst,
    input              rinc,
    output [W-1:0]     rdata,
    output reg         rempty
);
    reg  [W-1:0] mem [0:15];
    reg  [4:0]   wbin, wgray, rbin, rgray;
    reg  [4:0]   wq1, wq2;          // read pointer in the write clock
    reg  [4:0]   rq1, rq2;          // write pointer in the read clock

    wire         wgo   = winc & ~wfull;
    wire [4:0]   wbin1 = wbin + {4'd0, wgo};
    wire [4:0]   wgray1 = (wbin1 >> 1) ^ wbin1;

    always @(posedge wclk)
        if (wgo)
            mem[wbin[3:0]] <= wdata;

    always @(posedge wclk or posedge wrst)
        if (wrst) begin
            wbin <= 5'd0; wgray <= 5'd0; wfull <= 1'b0;
            wq1 <= 5'd0; wq2 <= 5'd0;
        end
        else begin
            wbin <= wbin1;
            wgray <= wgray1;
            wfull <= (wgray1 == {~wq2[4:3], wq2[2:0]});
            wq1 <= rgray;
            wq2 <= wq1;
        end

    wire         rgo   = rinc & ~rempty;
    wire [4:0]   rbin1 = rbin + {4'd0, rgo};
    wire [4:0]   rgray1 = (rbin1 >> 1) ^ rbin1;

    assign rdata = mem[rbin[3:0]];

    always @(posedge rclk or posedge rrst)
        if (rrst) begin
            rbin <= 5'd0; rgray <= 5'd0; rempty <= 1'b1;
            rq1 <= 5'd0; rq2 <= 5'd0;
        end
        else begin
            rbin <= rbin1;
            rgray <= rgray1;
            rempty <= (rgray1 == rq2);
            rq1 <= wgray;
            rq2 <= rq1;
        end
endmodule

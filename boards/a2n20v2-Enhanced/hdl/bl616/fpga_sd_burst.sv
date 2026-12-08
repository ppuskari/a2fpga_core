// M9: one shared 512-byte RX/TX RAM. A1 RX unchanged, A2 sends
// 512 staged bytes + CRC16. MCU owns token, response and busy handling.
module fpga_sd_burst (
    input wire clk,rst_n,start_i,start_write_i,abort_i,cs_n_i,sd_busy_i,
    input wire [7:0] sd_rx_data_i,
    output reg sd_tx_start_o,
    output wire [7:0] sd_tx_data_o,
    output wire active_o,
    output reg complete_o,error_o,
    input wire rd_req_i,
    input wire [8:0] rd_addr_i,
    output reg rd_valid_o,
    output wire [7:0] rd_data_o,
    input wire wr_req_i,
    input wire [8:0] wr_addr_i,
    input wire [7:0] wr_data_i
);
    localparam [2:0] IDLE=0,LAUNCH=1,WAIT_BUSY=2,WAIT_DONE=3,COMPLETE=4,PREFETCH=5;
    localparam [1:0] PAYLOAD=0,CRC_HI=1,CRC_LO=2;
    reg [2:0] state;
    reg [1:0] tx_phase;
    reg write_mode;
    reg [8:0] byte_index;
    reg [15:0] crc;
    // Force this sector RAM into BSRAM, not a 4096-bit register bank.
    reg [7:0] buffer [0:511] /* synthesis syn_ramstyle = "block_ram" */;
    reg [7:0] ram_q;
    function automatic [15:0] crc16_byte;
        input [15:0] c;
        input [7:0] d;
        reg [15:0] v;
        integer i;
        begin
            v=c ^ {d,8'h00};
            for(i=0;i<8;i=i+1)
                v=(v<<1) ^ (v[15] ? 16'h1021 : 16'h0000);
            crc16_byte=v;
        end
    endfunction
    assign active_o=(state==PREFETCH || state==LAUNCH ||
                     state==WAIT_BUSY || state==WAIT_DONE);
    assign sd_tx_data_o=!write_mode ? 8'hFF :
        tx_phase==CRC_HI ? crc[15:8] :
        tx_phase==CRC_LO ? crc[7:0] : ram_q;
    assign rd_data_o=ram_q;
    // Explicit muxes BEFORE the RAM ports. Gowin must see exactly one
    // indexed write and one indexed synchronous read, not two mutually
    // exclusive writes/read expressions that may defeat RAM inference.
    // No reset on the array or data output. All reset/ownership logic
    // is external to the memory template.
    wire host_wr = rst_n && wr_req_i && !active_o &&
                   !start_i && !start_write_i && !abort_i;
    wire rx_wr = rst_n && state==WAIT_DONE && !write_mode &&
                 !sd_busy_i && !abort_i && !cs_n_i &&
                 !start_i && !start_write_i;
    wire ram_we = host_wr || rx_wr;
    wire [8:0] ram_waddr = host_wr ? wr_addr_i : byte_index;
    wire [7:0] ram_wdata = host_wr ? wr_data_i : sd_rx_data_i;
    wire tx_rd = active_o && write_mode;
    wire ram_re = tx_rd || rd_req_i;
    wire [8:0] ram_raddr = tx_rd ? byte_index : rd_addr_i;

    always @(posedge clk) begin
        if(ram_we)
            buffer[ram_waddr] <= ram_wdata;
    end
    always @(posedge clk) begin
        if(ram_re)
            ram_q <= buffer[ram_raddr];
    end
    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) rd_valid_o<=0;
        else rd_valid_o<=rd_req_i;
    end
    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            state<=IDLE; byte_index<=0; write_mode<=0; tx_phase<=PAYLOAD;
            crc<=0; sd_tx_start_o<=0; complete_o<=0; error_o<=0;
        end else begin
            sd_tx_start_o<=0;
            if(abort_i) begin
                state<=IDLE; complete_o<=0; error_o<=0;
            end else if(start_i || start_write_i) begin
                if(active_o || sd_busy_i || cs_n_i || (start_i && start_write_i)) begin
                    state<=COMPLETE; complete_o<=1; error_o<=1;
                end else begin
                    byte_index<=0; write_mode<=start_write_i;
                    tx_phase<=PAYLOAD; crc<=0; complete_o<=0; error_o<=0;
                    state<=start_write_i ? PREFETCH : LAUNCH;
                end
            end else if(active_o && cs_n_i) begin
                state<=COMPLETE; complete_o<=1; error_o<=1;
            end else case(state)
                IDLE: ;
                PREFETCH: state<=LAUNCH;
                LAUNCH: if(!sd_busy_i) begin sd_tx_start_o<=1; state<=WAIT_BUSY; end
                WAIT_BUSY: if(sd_busy_i) state<=WAIT_DONE;
                WAIT_DONE: if(!sd_busy_i) begin
                    if(!write_mode) begin
                        if(byte_index==511) begin state<=COMPLETE; complete_o<=1; end
                        else begin byte_index<=byte_index+1'b1; state<=LAUNCH; end
                    end else if(tx_phase==PAYLOAD) begin
                        crc<=crc16_byte(crc,ram_q);
                        if(byte_index==511) begin tx_phase<=CRC_HI; state<=LAUNCH; end
                        else begin byte_index<=byte_index+1'b1; state<=PREFETCH; end
                    end else if(tx_phase==CRC_HI) begin tx_phase<=CRC_LO; state<=LAUNCH; end
                    else begin state<=COMPLETE; complete_o<=1; end
                end
                COMPLETE: ;
                default: state<=IDLE;
            endcase
        end
    end
endmodule

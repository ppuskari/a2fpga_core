// A7: opt-in nonblocking local PCM capture, separate from SPACE6 receiver.
// Four complete 256-frame banks; producer (pixel) never waits for consumer.
// Gray-coded bank ownership only crosses domains. Completed banks and their
// CRC remain immutable until MCU acknowledges with POP. Drop newest on full.
module mcu_audio_capture (
    input wire pixel_clk, logic_clk, rst_n,
    input wire sample_valid_i,
    input wire [15:0] sample_l_i, sample_r_i,
    input wire spi_wr_i,
    input wire [23:0] spi_wr_addr_i,
    input wire [7:0] spi_wr_data_i,
    input wire spi_rd_i,
    input wire [23:0] spi_rd_addr_i,
    output reg spi_rd_valid_o,
    output wire [7:0] spi_rd_data_o
);
    (* ram_style = "block" *) reg [31:0] mem [0:1023];
    reg [15:0] bank_crc [0:3];
    reg [2:0] wr_bin, wr_gray, rd_bin, rd_gray;
    (* async_reg = "true" *) reg [2:0] rd_sync1, rd_sync2, wr_sync1, wr_sync2;
    reg enable_r;
    (* async_reg = "true" *) reg en_sync1, en_sync2, run_sync1, run_sync2;
    reg [7:0] frame_index;
    reg [15:0] crc_r, drops_bin, drops_gray;
    (* async_reg = "true" *) reg [15:0] drops_sync1, drops_sync2;

    function automatic [2:0] gray3(input [2:0] b);
        gray3 = b ^ (b >> 1);
    endfunction
    function automatic [2:0] ungray3(input [2:0] g);
        ungray3 = {g[2],g[2]^g[1],g[2]^g[1]^g[0]};
    endfunction
    function automatic [15:0] ungray16(input [15:0] g);
        integer i;
        begin
            ungray16[15] = g[15];
            for (i=14; i>=0; i=i-1)
                ungray16[i] = ungray16[i+1] ^ g[i];
        end
    endfunction
    // CRC16-CCITT (initial FFFF, polynomial 1021, no final XOR).
    // Byte order is L lo, L hi, R lo, R hi; bits MSB-first in each byte.
    function automatic [15:0] crc_frame(input [15:0] old_crc, input [31:0] d);
        reg [15:0] v;
        integer i,j;
        begin
            v = old_crc;
            for(i=0;i<4;i=i+1)
                for(j=7;j>=0;j=j-1)
                    v = {v[14:0],1'b0} ^ ((v[15]^d[i*8+j]) ? 16'h1021 : 16'h0000);
            crc_frame=v;
        end
    endfunction

    wire full_w = wr_gray == {~rd_sync2[2:1],rd_sync2[0]};
    wire ready_w = wr_sync2 != rd_gray;
    wire [31:0] frame_w = {sample_r_i,sample_l_i};
    wire [15:0] crc_next_w = crc_frame(crc_r,frame_w);
    wire capture_w = rst_n && en_sync2 && sample_valid_i && !full_w;
    wire [15:0] drops_next_w = drops_bin + 16'd1;
    // RAM write port has no reset, enabling distributed or BSRAM inference.
    always @(posedge pixel_clk)
        if(capture_w) mem[{wr_bin[1:0],frame_index}] <= frame_w;

    always @(posedge pixel_clk) begin
        if(!rst_n) begin
            en_sync1<=0; en_sync2<=0; rd_sync1<=0; rd_sync2<=0;
            wr_bin<=0; wr_gray<=0; frame_index<=0; crc_r<=16'hffff;
            drops_bin<=0; drops_gray<=0;
        end else begin
            en_sync1<=enable_r; en_sync2<=en_sync1;
            rd_sync1<=rd_gray; rd_sync2<=rd_sync1;
            if(!en_sync2) begin
                // Discard unfinished bank only. Completed banks are still owned
                // by the logic side and must be explicitly popped before restart.
                frame_index<=0; crc_r<=16'hffff;
            end else if(sample_valid_i) begin
                if(full_w) begin
                    drops_bin<=drops_next_w;
                    drops_gray<=drops_next_w^(drops_next_w>>1);
                end else if(frame_index==8'hff) begin
                    bank_crc[wr_bin[1:0]]<=crc_next_w;
                    wr_bin<=wr_bin+3'd1;
                    wr_gray<=gray3(wr_bin+3'd1);
                    frame_index<=0; crc_r<=16'hffff;
                end else begin
                    frame_index<=frame_index+8'd1; crc_r<=crc_next_w;
                end
            end
        end
    end

    // Read aperture: 900000..900009 snapshot; 901000..9013FF oldest bank.
    // 900000 write bit0 enable; 900001 write A5 acknowledges one ready bank.
    wire data_req_w = spi_rd_i && spi_rd_addr_i[23:10]==14'h2404 && ready_w;
    reg [31:0] read_word;
    always @(posedge logic_clk)
        if(data_req_w) read_word<=mem[{rd_bin[1:0],spi_rd_addr_i[9:2]}];

    reg data_valid_r;
    reg [1:0] byte_lane_r;
    reg [7:0] status_data_r, flags_snapshot;
    reg [15:0] crc_snapshot, drops_snapshot;
    reg [2:0] depth_snapshot;
    wire [15:0] drop_count_w = ungray16(drops_sync2);
    wire [7:0] read_byte_w = byte_lane_r==0 ? read_word[7:0] :
        byte_lane_r==1 ? read_word[15:8] :
        byte_lane_r==2 ? read_word[23:16] : read_word[31:24];
    assign spi_rd_data_o = data_valid_r ? read_byte_w : status_data_r;
    always @(posedge logic_clk) begin
        if(!rst_n) begin
            enable_r<=0; rd_bin<=0; rd_gray<=0;
            wr_sync1<=0; wr_sync2<=0; run_sync1<=0; run_sync2<=0;
            drops_sync1<=0; drops_sync2<=0;
            spi_rd_valid_o<=0; data_valid_r<=0; byte_lane_r<=0;
            status_data_r<=0; flags_snapshot<=0; crc_snapshot<=0;
            drops_snapshot<=0; depth_snapshot<=0;
        end else begin
            wr_sync1<=wr_gray; wr_sync2<=wr_sync1;
            run_sync1<=en_sync2; run_sync2<=run_sync1;
            drops_sync1<=drops_gray; drops_sync2<=drops_sync1;
            if(spi_wr_i && spi_wr_addr_i==24'h900000)
                enable_r<=spi_wr_data_i[0];
            if(spi_wr_i && spi_wr_addr_i==24'h900001 &&
               spi_wr_data_i==8'ha5 && ready_w) begin
                rd_bin<=rd_bin+3'd1; rd_gray<=gray3(rd_bin+3'd1);
            end
            spi_rd_valid_o<=spi_rd_i;
            data_valid_r<=data_req_w;
            byte_lane_r<=spi_rd_addr_i[1:0];
            status_data_r<=0;
            if(spi_rd_i && spi_rd_addr_i[23:4]==20'h90000) begin
                if(spi_rd_addr_i[3:0]==0) begin
                    flags_snapshot<={5'b0,run_sync2,enable_r,ready_w};
                    drops_snapshot<=drop_count_w;
                    crc_snapshot<=ready_w ? bank_crc[rd_bin[1:0]] : 16'h0;
                    depth_snapshot<=ungray3(wr_sync2)-rd_bin;
                end
                case(spi_rd_addr_i[3:0])
                    0: status_data_r<=8'h41; // A
                    1: status_data_r<=8'h43; // C
                    2: status_data_r<=8'h01; // version
                    3: status_data_r<=flags_snapshot;
                    4: status_data_r<=drops_snapshot[7:0];
                    5: status_data_r<=drops_snapshot[15:8];
                    6: status_data_r<=crc_snapshot[7:0];
                    7: status_data_r<=crc_snapshot[15:8];
                    8: status_data_r<={5'b0,depth_snapshot};
                    9: status_data_r<=8'h04; // bank count
                    default: status_data_r<=0;
                endcase
            end
        end
    end
endmodule

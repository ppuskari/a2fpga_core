`timescale 1ns/1ps
module crossings_tb;
    reg clk=0,pix=0,rst_n=0,track_i=1;
    reg [3:0] border_index_i;
    reg [8:0] fifo_rd_ptr_r,fifo_wr_ptr_r,last_fetched_line_r;
    reg [9:0] wr_y_r,x=0,y=0;
    reg [10:0] wr_width_r=560,wr_x_r,fetch_word_r;
    reg pad_text=0,frame_pending_r=0,frame_start_w=0;
    reg fifo_full_w=0,fifo_pop_w=0,fb_we_r=0,read_request=0;
    reg pair_we_o;
    reg [7:0] pair_row_o,pair_data_o;
    reg [17:0] fetched_pair_o;
    `include "observer.svh"
    wire [3:0] sample;
    wire replay;
    gs_border_history hist(.clk(clk),.pix(pix),.rst_n(rst_n),.hsync(1'b0),.vsync(1'b0),
        .line(9'd0),.color(4'd0),.shr(1'b1),.live_shr(1'b0),.legacy(1'b1),
        .text_fg(4'd15),.text_bg(4'd0),.track_i(track_i),.pair_we_i(pair_we_o),
        .pair_row_i(pair_row_o),.pair_data_i(pair_data_o),.fetched_pair_i(fetched_pair_o),
        .x(x),.y(y),.replay(replay),.sample(sample));
    task automatic logic_tick;
        #1;clk=1;#1;clk=0;
    endtask
    task automatic pixel(input integer col);
        x=col;#1;pix=1;#1;pix=0;
    endtask
    integer fd,n=0,row,prior_pair,new_pair,want,way,up=0,down=0,j,copy;
    reg [19:0] ops;
    initial begin
        fd=$fopen("cases","r");
        if(!fd) $fatal(1,"cases");
        while($fscanf(fd,"%d %d %d %h %d %d",row,prior_pair,new_pair,ops,want,way)==6) begin
            rst_n=0;logic_tick();pixel(0);rst_n=1;
            wr_y_r=row;last_fetched_line_r=row;
            hist.events[768+row]=prior_pair;
            hist.valid=1; hist.display_legacy=1; hist.display_pair=1;
            hist.display_count=0;
            y=row==0?35:45+row*2;
            repeat(3) pixel(770); hist.valid=1;
            border_index_i=new_pair>>4; logic_tick();
            fb_we_r=1; wr_x_r=0;logic_tick();
            fifo_wr_ptr_r=n;wr_x_r=1;logic_tick();fb_we_r=0;
            // Push each side and dequeue at its actual ticket. Omitted
            // words are implicit, including reuse of low address bits.
            for(j=4;j>=0;j=j-1) begin
                case(ops[4*j+:4])
                    1: begin pixel(800);pixel(801);end
                    2,3: begin
                        read_request=1;fetch_word_r=ops[4*j+:4]==2?0:278;
                        logic_tick();read_request=0;
                    end
                    4: begin
                        fifo_rd_ptr_r=n;fifo_pop_w=1;logic_tick();fifo_pop_w=0;
                        border_index_i=new_pair;logic_tick();
                        fb_we_r=1;wr_x_r=559;fifo_wr_ptr_r=n+279;logic_tick();fb_we_r=0;
                    end
                    5: begin
                        fifo_rd_ptr_r=n+279;fifo_pop_w=1;logic_tick();fifo_pop_w=0;logic_tick();
                    end
                endcase
            end
            y=47+2*row; repeat(3) pixel(750); pixel(784);
            if(!hist.use_sides || hist.events[768+row][7:0]!==new_pair[7:0]) $fatal(1,"row store or tag %d %h %h %h %b %h",row,ops,hist.events[768+row],new_pair,hist.use_sides,fetched_pair_o);
            for(copy=0;copy<2;copy=copy+1) begin
                pixel(848);pixel(857);
                if(!replay || sample!==want[7:4]) $fatal(1,"preline %d %h",row,ops);
                y=y+1;pixel(10);
                if(!replay || sample!==want[7:4]) $fatal(1,"left %d %h",row,ops);
                pixel(600);pixel(710);
                if(!replay || sample!==want[3:0]) $fatal(1,"right %d %h",row,ops);
            end
            n=n+1;
            if(way<0) up=up+1; else down=down+1;
        end
        if(up<10000 || down<10000) $fatal(1,"coverage");
        $display("PASS %0d edge cases, up=%0d down=%0d both HDMI copies",n,up,down);
        $finish;
    end
endmodule

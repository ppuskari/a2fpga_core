// Inject a completed bank at blanking. The existing history_tb drives capture.
module r5_edge_tb #(parameter VIEW=0, DELAY=0);
    reg pix=0, clk=0, rst_n=0;
    reg [9:0] x=0, y=500;
    wire replay, foreground;
    wire [3:0] sample;
    always #5 pix=~pix;
    gs_border_history #(.GS_VIEW(VIEW), .LEFT_DELAY(DELAY)) dut (
        .clk(clk), .pix(pix), .rst_n(rst_n), .hsync(1'b0), .vsync(1'b0),
        .shr(1'b1), .live_shr(1'b1), .legacy(1'b0), .color(4'd0),
        .text_fg(4'hf), .text_bg(4'd0), .line(9'd0), .x(x), .y(y),
        .replay(replay), .foreground(foreground), .sample(sample));
    localparam SCALE = VIEW ? 1 : 2;
    localparam X0 = VIEW==320 ? 180 : 0;
    localparam Y0 = VIEW ? 120 : 0;
    localparam EDGE = VIEW==320 ? 20 : 40;
    localparam WIDTH = VIEW==320 ? 360 : 720;
    integer i,j,xx,yy,row,want;
    initial begin
        repeat(3) @(negedge pix);
        rst_n=1;
        dut.request=1; dut.pending=1; dut.pending_count=7;
        dut.pending_legacy=0; dut.pending_bg_shift=0; dut.pending_first_color=1;
        dut.events[256]={8'd0,10'd0,5'd1};
        dut.events[257]={8'd20,10'd0,5'd2};
        dut.events[258]={8'd20,10'd1,5'd3};
        dut.events[259]={8'd20,10'd2,5'd4};
        dut.events[260]={8'd20,10'd3,5'd5};
        dut.events[261]={8'd20,10'(WIDTH-EDGE),5'd6};
        dut.events[262]={8'd21,10'd0,5'd7};
        repeat(5) @(negedge pix);
        y=480;
        repeat(4) @(negedge pix);
        for(i=-1; i<23*SCALE; i=i+1) begin
            for(j=0; j<858; j=j+1) begin
                @(negedge pix);
                x=j; y=(i+Y0+525)%525; #1;
                xx=((j+1)%858)-X0;
                yy=i+(j==857); row=yy/SCALE;
                if(yy>=0 && xx>=0 && xx<WIDTH) begin
                    if(replay !== (row<20 || xx<EDGE || xx>=WIDTH-EDGE))
                        $fatal(1,"mask x=%0d row=%0d",xx,row);
                    if(xx<EDGE && DELAY && row>=20) row=row-1;
                    want=row<20 ? 1 : row>20 ? 7 : xx<3 ? 2+xx : xx>=WIDTH-EDGE ? 6 : 5;
                    if(replay && sample!==want[3:0])
                        $fatal(1,"x=%0d y=%0d want=%0d got=%0d",xx,yy,want,sample);
                end
            end
        end
        $display("PASS view=%0d delay=%0d consecutive events, first pixel, left/right boundaries",VIEW,DELAY);
        $finish;
    end
endmodule

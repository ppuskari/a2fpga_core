module tb;
bit clk,pix,hsync,rst_n,vsync;
bit shr=1,live_shr=1;
bit [8:0] line;
bit [3:0] color;
bit [9:0] x=10,y=500;
wire replay,foreground;
wire [3:0] sample;
gs_border_history d(.*);
integer fd,t,a,v,n,i,j,logical_x,phase;
integer duplicate_mismatches=0, checked_pixels=0;
reg [3:0] first_copy [0:719];
string stim;
task pixel; begin #1;pix=1;#1;pix=0;end endtask
initial begin
if(!$value$plusargs("stim=%s",stim)) $fatal;
if(!$value$plusargs("phase=%d",phase)) phase=0;
fd=$fopen(stim,"r"); n=$fscanf(fd,"%d%d%d",t,a,v);
#1;clk=1;pixel;clk=0;rst_n=1;repeat(5)pixel;
for(i=-20;i<=242;i=i+1) begin
line=(i+262)%262;
for(j=0;j<3432;j=j+1) begin
while(n==3 && i*3432+j>=t+phase) begin
if(a==52) color=v[3:0]; else if(a==41) live_shr=v[7];
n=$fscanf(fd,"%d%d%d",t,a,v);
end
hsync=j==0;#1;clk=1;#1;clk=0;
end end
repeat(5)pixel;
x=0;y=480;pixel;
if(!d.valid)$fatal;
$display("count,%d",d.display_count);
y=524;
for(x=850;x<858;x=x+1)pixel;
for(y=0;y<480;y=y+1)begin
for(x=0;x<858;x=x+1)begin
#1;
logical_x=x+1;
// Look-ahead side x; omit the x=0 preline sample and use first copy
// as reference for row duplication. Include the full top and bottom.
if(y<480 && logical_x<720 &&
   (y<40 || y>=440 || logical_x<40 || logical_x>=680)) begin
    if(!replay || ^sample===1'bx)$fatal(1,"invalid at %0d,%0d",logical_x,y);
    if(!y[0]) begin
        first_copy[logical_x]=sample;
        $display("%0d,%0d,%0d", y/2-20,logical_x,sample);
    end else begin
        checked_pixels=checked_pixels+1;
        if(first_copy[logical_x]!==sample) duplicate_mismatches=duplicate_mismatches+1;
    end
end
pixel;
end end
$display("duplicates,%0d,%0d",checked_pixels,duplicate_mismatches);
end
endmodule

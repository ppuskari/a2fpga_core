module tb;
bit clk,pix,hsync,rst_n,vsync;
bit shr=1,live_shr=1;
bit [8:0] line;
bit [3:0] color;
bit [9:0] x=10,y=500;
wire replay,foreground;
wire [3:0] sample;
gs_border_history d(.*);
integer fd,t,a,v,n,i,j,k,l,r,phase; string stim;
task pixel; begin #1;pix=1;#1;pix=0;end endtask
initial begin
if(!$value$plusargs("phase=%d",phase)) phase=0;
if(!$value$plusargs("stim=%s",stim)) $fatal; fd=$fopen(stim,"r");
n=$fscanf(fd,"%d%d%d",t,a,v);
#1;clk=1;pixel;clk=0;rst_n=1;repeat(5)pixel;
for(i=-20;i<=242;i=i+1) begin
line=(i+262)%262;
for(j=0;j<3432;j=j+1) begin
if(n==3 && i*3432+j>=t+phase) begin
if(a==52)color=v;else live_shr=v[7];
n=$fscanf(fd,"%d%d%d",t,a,v);
end
hsync=j==0;#1;clk=1;#1;clk=0;
end end
repeat(5)pixel;
x=0;y=480;pixel;
if(!d.valid)$fatal;
$display("events=%d",d.display_count);
y=524;
for(x=850;x<858;x=x+1)pixel;
for(y=0;y<480;y=y+1)begin
l=0;r=0;
for(x=0;x<858;x=x+1)begin
#1;
if(y>=366 && y<=407 && (x<39 || (x>=679 && x<719)))begin
if(!replay || ^sample===1'bx)$fatal;
if(sample==1)begin if(x<39)l=l+1;else r=r+1;end
end
pixel;
end
if(l+r>0)$display("%d %d %d",y,l,r);
end
end
endmodule

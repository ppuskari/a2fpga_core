"""Controller, real CDC response FIFOs and observer, no SDRAM chip required."""
from pathlib import Path
import subprocess
import tempfile

here = Path(__file__).resolve().parent
hdl = here.parents[1]/'hdl'
cdc = (hdl/'sdram/mem_port_cdc.sv').read_text()
cdc = cdc.replace('mem_port_if.controller client,', '''input wire [20:0] client_addr, input wire [31:0] client_data,
    input wire [3:0] client_byte_en, input wire client_wr, client_rd, client_burst,
    output wire client_ready, client_available, output wire [31:0] client_q,''')
cdc = cdc.replace('mem_port_if.client sdram', '''output wire [20:0] sdram_addr, output wire [31:0] sdram_data,
    output wire [3:0] sdram_byte_en, output wire sdram_wr, sdram_rd, sdram_burst,
    input wire sdram_ready, sdram_available, input wire [31:0] sdram_q''')
src = (hdl/'video/sdram_framebuffer.sv').read_text()
with tempfile.TemporaryDirectory() as tmp:
    d = Path(tmp)
    (d/'cdc.sv').write_text(cdc.replace('client.','client_').replace('sdram.','sdram_'))
    (d/'observer.svh').write_text(src[src.index('    // R66.'):src.index('    // Drive read port')].replace('fb_write_port.ready','write_ack'))
    subprocess.run(['iverilog','-g2012','-s','arbiter_tb','-o','test',hdl/'sdram/sdram.sv',
                    d/'cdc.sv',here/'arbiter_tb.sv'],check=True,cwd=d)
    for phase in range(10):
        subprocess.run(['vvp','test',f'+phase={phase}'],check=True,cwd=d)

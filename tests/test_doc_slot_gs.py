"""Simulate the actual RTL decode and ownership logic for the IIgs DOC bridge.

Icarus does not support all board interface ports. Extract the exact policy
statements from the checked-out RTL, then give them synthetic packed bus
interfaces; do not duplicate the decode equations in this test.
"""
from pathlib import Path
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
top = (root / "boards/a2n20v2-Enhanced/hdl/top.sv").read_text()
glu = (root / "hdl/sound/sound_glu.sv").read_text()

def wire(src, name):
    return re.search(r"\bwire\s+" + name + r"\s*=[^;]+;", src).group(0)

slot = wire(top, "native_doc_slot_w")
policy = glu[glu.index("    wire gs_slot_claim_w ="):glu.index("    wire glu_sel_w =")]
parts = [
    wire(glu, "slot_direct_cap_w"),
    "logic gs_slot_session_r;",
    wire(glu, "native_owner_w"),
    policy,
    wire(glu, "glu_sel_w"),
    re.search(r"assign rd_en_o\s*=[^;]+;", glu).group(0),
]
tb = """
module tb;
    localparam AUDIO_MODE_MB_DOC=1, ENABLE=1, MB_DOC_MODE=1, USE_BSRAM=0;
    localparam [7:0] MOCKINGBOARD_ID=8'h04;
    localparam [15:0] SOUND_CONTROL_ADDR=16'hc03c;
    struct packed {
        logic sw_gs, m2sel_n, phi0, rw_n, data_in_strobe, system_reset_n, clk_logic;
        logic [15:0] addr;
    } a2bus_if;
    struct packed {
        logic dev_select_n, config_select_n;
        logic [2:0] slot;
        logic [7:0] card_id;
    } slot_if;
    logic audio_native_doc_w;
    logic [1:0] active_audio_mode_r, mcu_audio_mode_w;
    wire [1:0] audio_mode_i=active_audio_mode_r;
    wire rd_en_o;
""" + slot + """
    wire native_slot_sel_i=native_doc_slot_w;
""" + "\n".join(parts) + """
    task tick;
        begin
            #2; a2bus_if.clk_logic=1; #2; a2bus_if.clk_logic=0; #2;
        end
    endtask
    task check(input logic ok, input string why);
        begin
            #1;
            if (ok !== 1'b1) $fatal(1, "%s", why);
        end
    endtask
    initial begin
        a2bus_if='0; slot_if='0;
        a2bus_if.sw_gs=1; a2bus_if.phi0=1; a2bus_if.rw_n=1;
        slot_if.slot=4; slot_if.card_id=MOCKINGBOARD_ID; slot_if.config_select_n=1;
        audio_native_doc_w=1; active_audio_mode_r=3; mcu_audio_mode_w=3;
        tick(); a2bus_if.system_reset_n=1;
        a2bus_if.addr=16'hc03c; slot_if.dev_select_n=1; #2;
        check(native_gs_sel_w && !native_doc_slot_w && !rd_en_o && !slot_direct_w, "GS native snoop before claim");
        slot_if.dev_select_n=0; a2bus_if.addr=16'hc0c4; #2;
        check(native_doc_slot_w && rd_en_o && slot_direct_cap_w && !slot_direct_w, "signature read / cap does not claim");
        tick(); check(!gs_slot_session_r, "read probe did not claim");
        a2bus_if.m2sel_n=1; #2;
        check(!native_doc_slot_w && !rd_en_o, "GS M2SEL gate");
        a2bus_if.m2sel_n=0; slot_if.config_select_n=0; #2;
        check(!native_doc_slot_w, "configuration cycle excluded");
        slot_if.config_select_n=1; slot_if.slot=0; #2;
        check(!native_doc_slot_w, "slot zero excluded");
        slot_if.slot=4; slot_if.card_id=8'h99; #2;
        check(!native_doc_slot_w, "wrong card excluded");
        slot_if.card_id=MOCKINGBOARD_ID; a2bus_if.addr=16'hc400; #2;
        check(!native_doc_slot_w, "slot I/O ROM excluded");
        a2bus_if.addr=16'hc0c0; a2bus_if.rw_n=0; a2bus_if.data_in_strobe=1;
        mcu_audio_mode_w=2; #2;
        check(!gs_slot_claim_w, "transition excluded");
        mcu_audio_mode_w=3; #2;
        check(gs_slot_claim_w && slot_direct_w && native_slot_glu_sel_w && !rd_en_o, "first write uses slot transport");
        tick(); a2bus_if.data_in_strobe=0; a2bus_if.rw_n=1; #2;
        check(gs_slot_session_r && slot_direct_w, "persistent GS slot session");
        slot_if.dev_select_n=1; a2bus_if.addr=16'hc03d; #2;
        check(!native_gs_sel_w && !glu_sel_w && !rd_en_o && slot_direct_w, "no GS native snoop while virtual slot owns DOC");
        a2bus_if.system_reset_n=0; tick(); a2bus_if.system_reset_n=1; #2;
        check(native_gs_sel_w && !slot_direct_w, "Apple reset restores native snoop");
        a2bus_if.addr=16'hc0ca; slot_if.dev_select_n=0; a2bus_if.rw_n=0; a2bus_if.data_in_strobe=1; #2;
        check(gs_slot_claim_w && slot_direct_w && !native_slot_glu_sel_w, "transport command may claim");
        tick(); a2bus_if.data_in_strobe=0; active_audio_mode_r=0; mcu_audio_mode_w=0; audio_native_doc_w=0; tick();
        check(!gs_slot_session_r && !slot_direct_w && !native_doc_slot_w, "Enhanced releases session");
        active_audio_mode_r=3; mcu_audio_mode_w=3; audio_native_doc_w=1; a2bus_if.sw_gs=0; a2bus_if.m2sel_n=1;
        a2bus_if.addr=16'hc0c4; a2bus_if.rw_n=1; #2;
        check(native_doc_slot_w && rd_en_o && slot_direct_w && !native_gs_sel_w, "IIe/II+ existing direct decode");
        $display("PASS IIgs virtual DOC decode and ownership");
        $finish;
    end
endmodule
"""
with tempfile.TemporaryDirectory() as d:
    source = Path(d) / "tb.sv"
    executable = Path(d) / "tb"
    source.write_text(tb)
    subprocess.run(["iverilog", "-g2012", "-s", "tb", "-o", str(executable), str(source)], check=True)
    subprocess.run(["vvp", str(executable)], check=True)

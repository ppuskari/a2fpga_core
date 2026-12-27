"""R9B11 address model, not an RTL simulation. Run from the repo root."""
from pathlib import Path
from random import Random
from unittest import TestCase, main

class RowTests(TestCase):
    def test_wiring(self):
        video = Path('hdl/video')
        vgc = (video/'vgc_gen.sv').read_text(encoding='utf8')
        fb = (video/'sdram_framebuffer.sv').read_text(encoding='utf8')
        top = Path('boards/a2n20v2-Enhanced/hdl/top.sv').read_text(encoding='utf8')
        self.assertIn("pix_addr_r <= {5'b0, pixel_stream.scanline[7:0]} * 13'd40", vgc)
        self.assertIn('assign row_word_o = pix_addr_r;', vgc)
        self.assertIn("row_start_o <= 1'b1", vgc.split('ST_FETCH_SCB: begin')[1].split('ST_FETCH_PAL:')[0])
        self.assertIn(".shr_selected(use_vgc_r && !use_videx_r)", top)
        self.assertIn(".SHR_ROWS(1)", top)
        self.assertIn("wr_line_base_r <= {5'd0, shr_row_word, 3'b000}", fb)
        self.assertIn('frame_pending_r <= !source_rows_w;', fb)
        self.assertNotIn('GUARD_GS_REWIND', (video/'scan_timer.sv').read_text(encoding='utf8'))

    def test_all_packed_addresses(self):
        for y in range(200):
            base = ((40*y) & 8191) << 3
            self.assertEqual([base + (x >> 1) for x in range(1, 640, 2)],
                             list(range(320*y, 320*(y+1))))

    def test_missing_repeated_and_reordered_rows(self):
        rng = Random(11)
        rows = list(range(200))
        sequence = rows[:100] + rows + [199, 192, 0, 0, 198, 191]
        sequence += [rng.randrange(200) for _ in range(500)]
        for legacy in (True, False):
            memory = {}
            base = 0
            for y in sequence:
                if not legacy:
                    base = (40*y) << 3
                memory[base] = y
                base += 320
            self.assertEqual([memory[y*320] for y in rows] == rows, not legacy)
            if not legacy:
                self.assertEqual(max(memory)+319, 63999)
            else:
                self.assertEqual(memory[100*320], 0)

if __name__ == '__main__':
    main()

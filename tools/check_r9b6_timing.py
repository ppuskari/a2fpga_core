"""Check post-route Gowin Education timing for the Enhanced framebuffer."""
import html
import re
import sys
from pathlib import Path


def check(report):
    raw = report.read_text(errors="replace")
    rows = []
    for tr in re.findall(r"<tr\b[^>]*>(.*?)</tr>", raw, re.I | re.S):
        cells = re.findall(r"<td\b[^>]*>(.*?)</td>", tr, re.I | re.S)
        rows.append([html.unescape(re.sub(r"<[^>]+>", "", cell)).strip() for cell in cells])
    clocks = {"clk_logic": 54, "clk_pixel": 27, "clk_sdram": 108, "spi_sclk": 20}
    missing = set(clocks)
    endpoints = {"Setup", "Hold"}
    totals = {(name, kind) for name in clocks for kind in endpoints}
    failed = []
    for row in rows:
        if len(row) == 2 and row[0].endswith(" Violated Endpoints"):
            for kind in ("Setup", "Hold"):
                if row[0].endswith(kind + " Violated Endpoints"):
                    endpoints.discard(kind)
                    print(kind, "violated endpoints", row[1])
                    if int(row[1]) != 0:
                        failed.append(kind)
        elif len(row) >= 4 and row[2].endswith("(MHz)") and row[3].endswith("(MHz)"):
            name = row[1]
            target, actual = (float(v[:-5]) for v in row[2:4])
            print(f"{name} target {target:.3f} MHz, achieved {actual:.3f} MHz")
            missing.discard(name)
            if actual < target or target < clocks.get(name, 0):
                failed.append(name)
        elif len(row) == 4 and row[1] in ("Setup", "Hold"):
            totals.discard(tuple(row[:2]))
            if float(row[2]) != 0 or int(row[3]) != 0:
                failed.append(" ".join(row))
    if missing or endpoints or totals or failed:
        raise SystemExit(f"Timing unverified or failed. Missing {missing} {endpoints} {totals}. Violations {failed}")
    print("R9B6 timing PASS. All reported TNS and violation counts are zero.")


if __name__ == "__main__":
    check(Path(sys.argv[1]))

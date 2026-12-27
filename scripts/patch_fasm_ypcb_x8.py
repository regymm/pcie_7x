#!/usr/bin/env python3
"""Idempotent Stage-3 FASM verifier/patcher for YPCB-00338-1P1 PCIe Gen2 x8."""
from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

EXPECTED_GTX_TILES = sorted([
    "GTX_CHANNEL_3_X309Y306", "GTX_CHANNEL_2_X309Y295",
    "GTX_CHANNEL_1_X309Y277", "GTX_CHANNEL_0_X309Y266",
    "GTX_CHANNEL_3_X309Y254", "GTX_CHANNEL_2_X309Y243",
    "GTX_CHANNEL_1_X309Y225", "GTX_CHANNEL_0_X309Y214",
])
Q = chr(39)


def patch_and_audit(lines: list[str]) -> tuple[list[str], dict[str, int]]:
    stats: dict[str, int] = {
        "rxcdr_already_ok": 0,
        "rxcdr_patched": 0,
        "qpll_already_ok": 0,
        "qpll_patched": 0,
        "bufg_is_ignore_stripped": 0,
        "mim_dob_reg": 0,
        "mim_regclkb_patched": 0,
        "mim_regclkb_already_ok": 0,
    }

    # 1. RXCDR_CFG[63] = 1 across all 8 GTX channels (SSC + Quad 115 GTGREFCLK)
    rxcdr_zero = re.compile(r"^(.*\.RXCDR_CFG\[71:0\]\s*=\s*72" + Q + r"b00000011)0([01]{63})$")
    rxcdr_one = re.compile(r"^.*\.RXCDR_CFG\[71:0\]\s*=\s*72" + Q + r"b000000111[01]{63}$")
    out: list[str] = []
    for ln in lines:
        m = rxcdr_zero.match(ln)
        if m:
            out.append(m.group(1) + "1" + m.group(2))
            stats["rxcdr_patched"] += 1
        else:
            if rxcdr_one.match(ln):
                stats["rxcdr_already_ok"] += 1
            out.append(ln)
    if stats["rxcdr_patched"] + stats["rxcdr_already_ok"] != 8:
        raise ValueError(
            f"Expected 8 GTX RXCDR_CFG lines, found "
            f"{stats['rxcdr_already_ok']} ok + {stats['rxcdr_patched']} patched"
        )

    # 2. Exact 8 GTX tiles + CLK_COR_MIN_LAT=27 / CLK_COR_MAX_LAT=29
    text = "\n".join(out) + "\n"
    out_set = set(out)
    gtx_tiles = sorted(set(re.findall(r"GTX_CHANNEL_\d+_X\d+Y\d+", text)))
    if gtx_tiles != EXPECTED_GTX_TILES:
        raise ValueError(f"Unexpected GTX tiles: {gtx_tiles}")
    for tile in EXPECTED_GTX_TILES:
        min_lat = f"{tile}.GTXE2_CHANNEL.CLK_COR_MIN_LAT[5:0] = 6{Q}b011011"
        max_lat = f"{tile}.GTXE2_CHANNEL.CLK_COR_MAX_LAT[5:0] = 6{Q}b011101"
        if min_lat not in out_set or max_lat not in out_set:
            raise ValueError(f"Missing CLK_COR 27/29 latency setting on {tile}")

    # 3. QPLL_CFG Upper Band (27'h0680181, bit 6 = 0) + Quad 115 GTGREFCLK
    if "GTX_COMMON_X309Y283" not in text or "GTX_COMMON_X309Y231" not in text:
        raise ValueError("Missing GTX_COMMON_X309Y283 or GTX_COMMON_X309Y231")
    qpll_bad = re.compile(
        r"^(GTX_COMMON_X\d+Y\d+\.GTXE2_COMMON\.QPLL_CFG\[26:0\]\s*=\s*27"
        + Q
        + r"b00001101000000000011)1(000001)$"
    )
    qpll_ok = re.compile(
        r"^GTX_COMMON_X\d+Y\d+\.GTXE2_COMMON\.QPLL_CFG\[26:0\]\s*=\s*27"
        + Q
        + r"b000011010000000000110000001$"
    )
    out_q: list[str] = []
    for ln in out:
        m = qpll_bad.match(ln)
        if m:
            out_q.append(m.group(1) + "0" + m.group(2))
            stats["qpll_patched"] += 1
        else:
            if qpll_ok.match(ln):
                stats["qpll_already_ok"] += 1
            out_q.append(ln)
    out = out_q
    out_set = set(out)
    if stats["qpll_patched"] + stats["qpll_already_ok"] != 2:
        raise ValueError(
            f"Expected 2 QPLL_CFG lines, found "
            f"{stats['qpll_already_ok']} ok + {stats['qpll_patched']} patched"
        )
    gtg = "GTX_COMMON_X309Y231.GTXE2_COMMON_GTGREFCLK.GTXE2_CLK0_2"
    if gtg not in out_set:
        raise ValueError(f"Missing Quad 115 cross-quad reference feature: {gtg}")

    # 4. BUFGCTRL pclk_i1: strip IS_IGNORE0/1_INVERTED if emitted (idempotent)
    bufg_slots: dict[str, set[str]] = {}
    bufg_re = re.compile(r"^(CLK_BUFG_\w+\.BUFGCTRL\.BUFGCTRL_X\d+Y\d+)\.(.+)$")
    for ln in out:
        m = bufg_re.match(ln)
        if m:
            bufg_slots.setdefault(m.group(1), set()).add(m.group(2))
    dual_slots = [k for k, v in bufg_slots.items() if "ZINV_CE0" in v and "ZINV_CE1" in v]
    if len(dual_slots) == 1:
        pclk_slot = dual_slots[0]
        strip_set = {f"{pclk_slot}.IS_IGNORE0_INVERTED", f"{pclk_slot}.IS_IGNORE1_INVERTED"}
        filtered: list[str] = []
        for ln in out:
            if ln in strip_set:
                stats["bufg_is_ignore_stripped"] += 1
            else:
                filtered.append(ln)
        out = filtered
        out_set = set(out)
    elif len(dual_slots) > 1:
        raise ValueError(f"Expected at most 1 dual-input pclk_i1 BUFGCTRL, got {dual_slots}")

    # 5. RAMB36E1 PCIe MIM buffers (DOB_REG=1): ensure ZINV_REGCLKB + REGCLKB clock PIP
    dob_re = re.compile(r"^(BRAM_([LR])_X(\d+)Y(\d+))\.RAMB18_Y([01])\.DOB_REG$")
    dob_entries = []
    for ln in out:
        m = dob_re.match(ln)
        if m:
            dob_entries.append((m.group(1), m.group(2), int(m.group(3)), int(m.group(4)), int(m.group(5))))
    stats["mim_dob_reg"] = len(dob_entries)
    base_lines = list(out)
    for tile, side, x, y, half in dob_entries:
        pref = f"{tile}.RAMB18_Y{half}"
        zinv = f"{pref}.ZINV_REGCLKB"
        if zinv not in out_set:
            out.append(zinv)
            out_set.add(zinv)
            stats["mim_regclkb_patched"] += 1

        half_ch = "L" if half == 0 else "U"
        bram_ppip = f"{tile}.BRAM_FIFO36_REGCLKB{half_ch}.BRAM_CLK{half}_0"
        clk_pin = ("CLK_L" if side == "L" else "CLK") + str(half)
        src_pref = f"INT_{side}_X{x}Y{y + 1}.{clk_pin}."
        dst_pref = f"INT_{side}_X{x}Y{y}.{clk_pin}."
        src_hits = [ln for ln in base_lines if ln.startswith(src_pref)]
        if len(src_hits) == 1:
            gclk_src = src_hits[0][len(src_pref):]
            int_regclk = f"{dst_pref}{gclk_src}"
            added = False
            if int_regclk not in out_set:
                out.append(int_regclk)
                out_set.add(int_regclk)
                added = True
            if bram_ppip not in out_set:
                out.append(bram_ppip)
                out_set.add(bram_ppip)
                added = True
            if added:
                stats["mim_regclkb_patched"] += 1
            else:
                stats["mim_regclkb_already_ok"] += 1
        elif bram_ppip in out_set and any(ln.startswith(dst_pref) for ln in out_set):
            stats["mim_regclkb_already_ok"] += 1
        else:
            raise ValueError(
                f"Cannot infer REGCLKB clock source for {pref} (src_hits={src_hits})"
            )

    return out, stats


def main() -> int:
    ap = argparse.ArgumentParser(description="Verify and patch YPCB-00338-1P1 PCIe Gen2 x8 FASM.")
    ap.add_argument("input_fasm", type=Path)
    ap.add_argument("output_fasm", type=Path, nargs="?", help="Omit with --check to dry-run.")
    ap.add_argument("--check", action="store_true", help="Do not write output file.")
    args = ap.parse_args()

    lines = args.input_fasm.read_text(encoding="utf-8").splitlines()
    patched, stats = patch_and_audit(lines)
    print(
        f"RXCDR_CFG[63]=1: {stats['rxcdr_already_ok']}+{stats['rxcdr_patched']} | "
        f"QPLL_CFG: {stats['qpll_already_ok']}+{stats['qpll_patched']} | "
        f"BUFGCTRL IS_IGNORE stripped={stats['bufg_is_ignore_stripped']} | "
        f"MIM DOB_REG={stats['mim_dob_reg']} (regclkb ok={stats['mim_regclkb_already_ok']}, patched={stats['mim_regclkb_patched']})"
    )
    if not args.check:
        out_path = args.output_fasm or args.input_fasm
        out_path.write_text("\n".join(patched) + "\n", encoding="utf-8", newline="\n")
    print("PATCH_FASM_YPCB_X8_PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

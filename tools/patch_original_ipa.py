#!/usr/bin/env python3
"""
Patches a decrypted Agar.io v26.6.0 iOS .app bundle into an unsigned,
sideloadable .ipa injecting @rpath/libAgarParity.dylib via LC_LOAD_DYLIB.

- Never modifies the source original_ipa directory.
- Excludes agar.io.i64, SC_Info/, and _CodeSignature/ from the output IPA.
- Appends LC_LOAD_DYLIB (0x0C) in the existing empty Mach-O header padding.
- Patches Slice_Offline Mode - Settings.plist & GameConfiguration.json limits.
"""

import argparse
import json
import os
import plistlib
import shutil
import struct
import tempfile
import zipfile
from pathlib import Path

MH_MAGIC_64 = 0xFEEDFACF
LC_LOAD_DYLIB = 0x0C


def inject_load_dylib(binary_path: Path, dylib_install_name: str = "@rpath/libAgarParity.dylib") -> None:
    data = bytearray(binary_path.read_bytes())
    if len(data) < 32:
        raise RuntimeError(f"Mach-O too small: {binary_path}")

    magic, cputype, cpusubtype, filetype, ncmds, sizeofcmds, flags, reserved = struct.unpack_from("<IIIIIIII", data, 0)
    if magic != MH_MAGIC_64:
        raise RuntimeError(f"Expected 64-bit Mach-O (0xFEEDFACF), got 0x{magic:08x}")

    header_size = 32
    cursor = header_size
    min_section_fileoff = len(data)
    code_sig_offset = None
    code_sig_bytes = b""

    for idx in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, cursor)
        if cmdsize < 8:
            raise RuntimeError(f"Invalid Mach-O load command size {cmdsize} at {cursor}")

        if cmd == LC_LOAD_DYLIB:
            name_off = struct.unpack_from("<I", data, cursor + 8)[0]
            raw_name = data[cursor + name_off : cursor + cmdsize].split(b"\x00", 1)[0]
            if raw_name.decode("utf-8", errors="replace") == dylib_install_name:
                print(f"[macho] {dylib_install_name} already present; skipping injection.")
                return

        if cmd == 0x1D:  # LC_CODE_SIGNATURE (must stay final load command if present)
            if idx == ncmds - 1:
                code_sig_offset = cursor
                code_sig_bytes = bytes(data[cursor : cursor + cmdsize])

        if cmd == 0x19:  # LC_SEGMENT_64
            segname = data[cursor + 8 : cursor + 24].split(b"\x00", 1)[0].decode("ascii", errors="ignore")
            nsects = struct.unpack_from("<I", data, cursor + 64)[0]
            sec_cur = cursor + 72
            for _ in range(nsects):
                sec_offset = struct.unpack_from("<I", data, sec_cur + 48)[0]
                if sec_offset > 0 and segname == "__TEXT" and sec_offset < min_section_fileoff:
                    min_section_fileoff = sec_offset
                sec_cur += 80

        cursor += cmdsize

    cmd_end = header_size + sizeofcmds
    if cursor != cmd_end:
        raise RuntimeError(f"Header mismatch: cursor={cursor} != cmd_end={cmd_end}")

    name_bytes = dylib_install_name.encode("utf-8") + b"\x00"
    raw_size = 24 + len(name_bytes)
    cmdsize = (raw_size + 7) & ~7  # 8-byte alignment for 64-bit Mach-O

    free_pad = min_section_fileoff - cmd_end
    if free_pad < cmdsize:
        raise RuntimeError(f"Insufficient Mach-O header padding: need {cmdsize}, have {free_pad}")

    if any(b != 0 for b in data[cmd_end : cmd_end + cmdsize]):
        raise RuntimeError("Target Mach-O header padding region is non-zero; refusing to overwrite.")

    # dylib_command: cmd (u32), cmdsize (u32), name.offset (u32=24), timestamp (u32=2),
    # current_version (u32=0x10000), compatibility_version (u32=0x10000), name bytes + pad
    lc_bytes = struct.pack("<IIIIII", LC_LOAD_DYLIB, cmdsize, 24, 2, 0x00010000, 0x00010000) + name_bytes
    lc_bytes = lc_bytes.ljust(cmdsize, b"\x00")

    if code_sig_offset is not None:
        # Insert LC_LOAD_DYLIB before LC_CODE_SIGNATURE so LC_CODE_SIGNATURE stays last.
        data[code_sig_offset : code_sig_offset + cmdsize] = lc_bytes
        data[code_sig_offset + cmdsize : code_sig_offset + cmdsize + len(code_sig_bytes)] = code_sig_bytes
    else:
        data[cmd_end : cmd_end + cmdsize] = lc_bytes
    struct.pack_into("<II", data, 16, ncmds + 1, sizeofcmds + cmdsize)

    binary_path.write_bytes(data)
    print(f"[macho] Injected {dylib_install_name} before LC_CODE_SIGNATURE={code_sig_offset is not None} (cmdsize={cmdsize}, free_pad_before={free_pad}, ncmds={ncmds+1})")


def _encode_b(src_va: int, dst_va: int) -> bytes:
    delta = dst_va - src_va
    if delta % 4 != 0:
        raise ValueError(f"Unaligned branch offset {src_va:#x} -> {dst_va:#x}")
    imm26 = delta // 4
    if not -(1 << 25) <= imm26 < (1 << 25):
        raise ValueError(f"Branch out of range {src_va:#x} -> {dst_va:#x}")
    return struct.pack("<I", 0x14000000 | (imm26 & 0x03FFFFFF))


def _patch_bytes(data: bytearray, off: int, expected: bytes, replacement: bytes, label: str) -> None:
    cur = bytes(data[off : off + len(expected)])
    if cur == replacement:
        print(f"[patch] {label} already patched")
    elif cur == expected:
        data[off : off + len(replacement)] = replacement
        print(f"[patch] {label}")
    else:
        raise RuntimeError(f"Unexpected bytes at 0x{off:x} ({label}): {cur.hex()} != expected {expected.hex()}")


def patch_offline_binary_guards(binary_path: Path) -> None:
    """Patch offline guards, asset cache lookup, macro queue trampolines, joystick center-feed, and setTexture nil guard."""
    data = bytearray(binary_path.read_bytes())

    _patch_bytes(
        data,
        0x1A0F54,
        struct.pack("<II", 0xA9BE4FF4, 0xA9017BFD),
        struct.pack("<II", 0x52800000, 0xD65F03C0),
        "sub_1001A0F54 (0x1a0f54) -> mov w0, #0; ret",
    )

    _patch_bytes(
        data,
        0x1C42E4,
        struct.pack("<I", 0x910143E0),  # add x0, sp, #0x50
        struct.pack("<I", 0x1400000F),  # b #0x1001c4320
        "0x1c42e4 -> b #0x1001c4320 (plain plist loader)",
    )

    # 1. CacheManager::getCachedAsset (0x1877D4) -> return {(void*)1, nullptr} so all 7 asset loaders use CCTextureCache
    _patch_bytes(
        data,
        0x1877D4,
        struct.pack("<III", 0xD10243FF, 0xA90657F6, 0xA9074FF4),
        struct.pack("<III", 0xD2800029, 0xA9007D09, 0xD65F03C0),
        "CacheManager::getCachedAsset (0x1877d4) -> return hit stub",
    )

    # 2. Dead body of 0x1877D4 (0x1877E0..0x1878F0): 5 trampolines (cap=100 macro queue, nil guard, joystick mag, center-feed)
    cave_trampoline_a = (
        struct.pack(
            "<IIIII",
            0x39414408,  # ldrb w8, [x0, #0x51]
            0x7101911F,  # cmp w8, #100 (0x64)
            0x54000042,  # b.hs +8 (0x1001877f0)
            0x11000508,  # add w8, w8, #1
            0x39014408,  # strb w8, [x0, #0x51]
        )
        + _encode_b(0x1001877F4, 0x100049640)
    )
    expected_orig_a = struct.pack("<IIIIII", 0xA9087BFD, 0x910203FD, 0xAA0803F3, 0x39405C28, 0x13001D09, 0xF940042A)
    _patch_bytes(data, 0x1877E0, expected_orig_a, cave_trampoline_a, "Trampoline A (0x1877e0) macro shot queue counter (cap=100)")

    _patch_bytes(
        data,
        0x49638,
        struct.pack("<I", 0x52800028),  # mov w8, #1
        _encode_b(0x100049638, 0x1001877E0),
        "ShootMass lambda (0x49638) -> Trampoline A",
    )

    cave_trampoline_b = (
        struct.pack(
            "<IIIIIIII",
            0xA9402A69,  # ldp x9, x10, [x19]
            0xEB0A013F,  # cmp x9, x10
            0x54000120,  # b.eq +0x24 (0x10018782c)
            0x39414668,  # ldrb w8, [x19, #0x51]
            0x340000E8,  # cbz w8, +0x1c (0x10018782c)
            0x51000508,  # sub w8, w8, #1
            0x39014668,  # strb w8, [x19, #0x51]
            0x340000A8,  # cbz w8, +0x14 (0x100187830)
        )
        + struct.pack("<II", 0xAA1303E1, 0xAA1403E0)  # mov x1, x19; mov x0, x20
        + _encode_b(0x100187828, 0x100044F40)
        + struct.pack("<I", 0x3901467F)  # strb wzr, [x19, #0x51]
        + _encode_b(0x100187830, 0x100045038)
    )
    expected_orig_b = struct.pack(
        "<IIIIIIIIIIIII",
        0xB4000CA8, 0xAA0003F4, 0xF9401C08, 0xF9400C09,
        0xEB09011F, 0x54000421, 0xAA0103F5, 0xAA1403E0,
        0x97FA6720, 0xB4000B80, 0x9100A296, 0xF9401A80,
        0x910063E3,
    )
    _patch_bytes(data, 0x187800, expected_orig_b, cave_trampoline_b, "Trampoline B (0x187800) macro shot queue drain")

    _patch_bytes(
        data,
        0x45034,
        struct.pack("<I", 0x3901467F),  # strb wzr, [x19, #0x51]
        _encode_b(0x100045034, 0x100187800),
        "doShootMass tail (0x45034) -> Trampoline B",
    )

    cave_trampoline_c = (
        struct.pack(
            "<III",
            0xB4000081,  # cbz x1, +0x10 (0x100187850)
            0xF9001801,  # str x1, [x0, #0x30]
            0xAA0103E0,  # mov x0, x1
        )
        + _encode_b(0x10018784C, 0x10215111C)
        + struct.pack("<II", 0xD2800000, 0xD65F03C0)  # mov x0, #0; ret
    )
    expected_orig_c = struct.pack("<IIIIII", 0xAA0003E3, 0xF9401A81, 0xAA1603E0, 0xAA1603E2, 0x97FA65BA, 0xF9000FF5)
    _patch_bytes(data, 0x187840, expected_orig_c, cave_trampoline_c, "Trampoline C (0x187840) setTexture nil guard")

    _patch_bytes(
        data,
        0x36F69C,
        struct.pack("<I", 0xF9001801),  # str x1, [x0, #0x30]
        _encode_b(0x10036F69C, 0x100187840),
        "setTexture (0x36f69c) -> Trampoline C",
    )

    # Trampoline D (0x187860..0x18787c): preserve joystick magnitude <= 1.0 in OfflineModeManagerPImpl::setDirection
    cave_trampoline_d = (
        struct.pack(
            "<IIIIII",
            0x1F020C41,  # fmadd s1, s2, s2, s3
            0x1E21C024,  # fsqrt s4, s1
            0x1E2E1005,  # fmov s5, #1.0
            0x1E254884,  # fmax s4, s4, s5
            0x1E241841,  # fdiv s1, s2, s4
            0x1E241800,  # fdiv s0, s0, s4
        )
        + _encode_b(0x100187878, 0x100048F54)
    )
    expected_orig_d = struct.pack("<IIIIIII", 0x910063E3, 0x910003E4, 0xAA1403E0, 0xAA1503E1, 0x94000182, 0xA942A009, 0xA9002269)
    _patch_bytes(data, 0x187860, expected_orig_d, cave_trampoline_d, "Trampoline D (0x187860) inward joystick magnitude")

    _patch_bytes(
        data,
        0x48F44,
        struct.pack("<I", 0x1F020C41),  # fmadd s1, s2, s2, s3
        _encode_b(0x100048F44, 0x100187860),
        "setDirection (0x48f44) -> Trampoline D",
    )

    # Stop raw inputDirection from overwriting per-cell cursor-aimed facing vector [cell+0x1c]
    _patch_bytes(
        data,
        0x48FBC,
        struct.pack("<I", 0x2D038141),  # stp s1, s0, [x10, #0x1c]
        struct.pack("<I", 0xD503201F),  # nop
        "setDirection (0x48fbc) nop raw facing overwrite",
    )

    # Trampoline E (0x187880..0x1878bc): aim [cell+0x1c] along per-cell velocity while moving, preserve heading when stopped
    cave_trampoline_e = (
        struct.pack(
            "<IIIIIIIIIIIIII",
            0xFC024100,  # stur d0, [x8, #0x24]
            0x39414269,  # ldrb w9, [x19, #0x50] (PlayerRecord.stopped)
            0x35000189,  # cbnz w9, +0x30 (0x1001878b8 -> skip facing overwrite when joystick centered!)
            0x5E0C0401,  # mov s1, v0.s[1]
            0x1E210821,  # fmul s1, s1, s1
            0x1F000401,  # fmadd s1, s0, s0, s1
            0x52A75069,  # movz w9, #0x3a83, lsl #16 (~0.001f float)
            0x1E270122,  # fmov s2, w9
            0x1E222020,  # fcmp s1, s2
            0x540000A4,  # b.mi +0x14 (0x1001878b8 -> preserve angle on tiny vel)
            0x1E21C021,  # fsqrt s1, s1
            0x0E040421,  # dup v1.2s, v1.s[0]
            0x2E21FC00,  # fdiv v0.2s, v0.2s, v1.2s
            0xFC01C100,  # stur d0, [x8, #0x1c]
        )
        + _encode_b(0x1001878B8, 0x10004FFD0)
    )
    expected_orig_e = struct.pack(
        "<IIIIIIIIIIIIIII",
        0x91002108, 0xC85F7D09, 0x91000529, 0xC80A7D09,
        0x35FFFFAA, 0x14000041, 0xD0017FC8, 0xF9439900,
        0x94837970, 0x94804237, 0xAA0003F5, 0xAA1403E0,
        0x940000C1, 0xAA0003E1, 0x910003E0,
    )
    _patch_bytes(data, 0x187880, expected_orig_e, cave_trampoline_e, "Trampoline E (0x187880) stopped-safe velocity aim")

    _patch_bytes(
        data,
        0x4FFCC,
        struct.pack("<I", 0xFC024100),  # stur d0, [x8, #0x24]
        _encode_b(0x10004FFCC, 0x100187880),
        "move_entity_part2 (0x4ffcc) -> Trampoline E",
    )

    # Keep OfflineModeManager running when MenuPause opens instead of freezing simulation
    _patch_bytes(
        data,
        0x2E62B0,
        struct.pack("<I", 0x97F55C7B),  # bl OfflineModeManager::pause
        struct.pack("<I", 0xD503201F),  # nop
        "OfflineModeArenaState::onPauseButtonPress (0x2e62b0) nop OfflineModeManager::pause",
    )

    # Sync QuadTree & clamp arena bounds whenever collideStep applies delta_a8 (+0xa8)
    expected_orig_qt = bytes.fromhex(
        "e85240a9f40200b4892200912a7d5fc84a0500912a7d0bc8abffff35000940fd"
        "015540fd00d4210e000900fd8822009109fd5fc82a0500d10afd0bc8abffff35"
        "890100b5880240f9080940f9e00314aa00013fd6e00314aafc0f849405000014"
        "000940fd015540fd00d4210e000900fd"
    )
    def _enc_b_u32(from_va: int, to_va: int) -> int:
        return 0x14000000 | (((to_va - from_va) >> 2) & 0x03FFFFFF)
    def _enc_bl(from_va: int, to_va: int) -> int:
        return 0x94000000 | (((to_va - from_va) >> 2) & 0x03FFFFFF)
    def _enc_cbz_x(reg: int, from_va: int, to_va: int) -> int:
        return 0xB4000000 | ((((to_va - from_va) >> 2) & 0x7FFFF) << 5) | reg
    qt_insns = [
        0xF94002E8,                                # ldr x8, [x23]
        0xF9405509,                                # ldr x9, [x8, #0xa8]
        _enc_cbz_x(9, 0x10004BF00, 0x10004BF68),   # cbz x9, 0x10004bf68
        0xFD400900,                                # ldr d0, [x8, #0x10]
        0xFD405501,                                # ldr d1, [x8, #0xa8]
        0x0E21D400,                                # fadd v0.2s, v0.2s, v1.2s
        0xD10043FF,                                # sub sp, sp, #0x10
        0xFD0003E0,                                # str d0, [sp]
        0xBD400D00,                                # ldr s0, [x8, #0xc]
        0xAA1303E0,                                # mov x0, x19
        0x910003E1,                                # mov x1, sp
        _enc_bl(0x10004BF24, 0x10004C888),         # bl clampPos
        0xAA1303E0,                                # mov x0, x19
        0xAA1703E1,                                # mov x1, x23
        0x910003E2,                                # mov x2, sp
        _enc_bl(0x10004BF34, 0x10004C8F0),         # bl quadTreeUpdate
        0x910043FF,                                # add sp, sp, #0x10
        _enc_b_u32(0x10004BF3C, 0x10004BF68),      # b 0x10004bf68
    ]
    while len(qt_insns) < 28:
        qt_insns.append(0xD503201F)
    _patch_bytes(
        data,
        0x4BEF8,
        expected_orig_qt,
        b"".join(struct.pack("<I", w) for w in qt_insns),
        "collideStep (0x4bef8) clamp + quadTreeUpdate after delta_a8",
    )

    binary_path.write_bytes(data)


def _sanitize_for_plist(obj):
    if obj is None:
        return ""
    if isinstance(obj, dict):
        return {str(k): _sanitize_for_plist(v) for k, v in obj.items()}
    if isinstance(obj, list):
        return [_sanitize_for_plist(v) for v in obj]
    return obj


def _patch_ftue_entries(entries: list) -> None:
    for entry in entries:
        if not isinstance(entry, dict):
            continue
        k = entry.get("key", {}).get("_value")
        v = entry.get("value")
        if not isinstance(v, dict):
            continue
        inner = v.get("_value")
        if k == "isNewUserFlowEnabled":
            if isinstance(inner, dict):
                for sk in ("A", "B", "Control", "default"):
                    if sk in inner:
                        inner[sk] = "NO"
            else:
                v["_value"] = "NO"
        elif k in ("classicMoreGamesUnlockLevel", "amountOfFTUEEasyModeGames", "minGamesBeforeSpawningAllTokens", "numberOfFTUEPotions"):
            if isinstance(inner, dict):
                for sk in ("A", "B", "Control", "default"):
                    if sk in inner:
                        inner[sk] = 0
            else:
                v["_value"] = 0
        elif k == "isEasyModeAllowedOnSoloLevelling":
            v["_value"] = "NO"


def patch_offline_configs(app_dir: Path) -> None:
    def _patch_off_settings_list(entries: list) -> None:
        for entry in entries:
            if not isinstance(entry, dict):
                continue
            k = entry.get("key", {}).get("_value")
            v = entry.get("value")
            if isinstance(v, dict):
                if k in ("maxAllowedMatches", "maxRewardedMatchesPerDay", "churnThresholdInSecs"):
                    v["_value"] = 999999
                elif k == "isOfflineAvailable":
                    v["_value"] = "YES"
                elif k == "spawnFeatureTokens":
                    inner = v.get("_value")
                    if isinstance(inner, dict):
                        for sk in ("A", "B", "Control", "default"):
                            if sk in inner:
                                inner[sk] = "YES"
                    else:
                        v["_value"] = "YES"
                elif k == "featureTokensPerArenaAreaUnit":
                    inner = v.get("_value")
                    if isinstance(inner, dict):
                        for sk in ("A", "B", "Control", "default"):
                            if sk in inner:
                                inner[sk] = 6.4e-07
                    else:
                        v["_value"] = 6.4e-07
                elif k == "botRelativeSizeAdvantage":
                    v["_value"] = 1.0
                elif k == "maxDecayRateForPlayer":
                    v["_value"] = 0.99998
                elif k == "maxDecayRateForBots":
                    v["_value"] = 0.99998
                elif k == "baseRadiusForAdaptedDecay":
                    v["_value"] = 10000
                elif k == "maxCellRadius":
                    v["_value"] = 3000
                elif k == "maxBotsInArena":
                    v["_value"] = 60
                elif k == "startingPopulationSize":
                    v["_value"] = 30
                elif k == "botMaxSplit":
                    v["_value"] = 16
                elif k == "minSizeViewportForBots":
                    v["_value"] = 1200
                elif k == "maxSizeViewportForBots":
                    v["_value"] = 3500
                elif k == "botUpdateRateInMillis":
                    v["_value"] = 25
                elif k == "botUpdateSkipRate":
                    v["_value"] = 1
                elif k == "startingPopulationType":
                    v["_value"] = "predator"
                elif k in ("timeToDeployBlinderBots", "timeToSpawnBots"):
                    v["_value"] = 15
        has_ft_rate = any(isinstance(e, dict) and e.get("key", {}).get("_value") == "featureTokensPerArenaAreaUnit" for e in entries)
        if not has_ft_rate:
            entries.append({"key": {"_value": "featureTokensPerArenaAreaUnit"}, "value": {"_value": 6.4e-07}})
        has_sft = any(isinstance(e, dict) and e.get("key", {}).get("_value") == "spawnFeatureTokens" for e in entries)
        if not has_sft:
            entries.append({"key": {"_value": "spawnFeatureTokens"}, "value": {"_value": "YES"}})

    def _patch_token_periods(entries: list) -> None:
        if not isinstance(entries, list) or not entries:
            return
        for row in entries:
            if not isinstance(row, dict):
                continue
            rid = str(row.get("id", {}).get("_value", ""))
            if rid == "default" or row is entries[-1]:
                if isinstance(row.get("startsAt"), dict):
                    row["startsAt"]["_value"] = "2020-01-01T00:00:00Z"
                if isinstance(row.get("endsAt"), dict):
                    row["endsAt"]["_value"] = "2099-12-31T23:59:59Z"
                if isinstance(row.get("multiplier"), dict) and not row["multiplier"].get("_value"):
                    row["multiplier"]["_value"] = 1

    pro_weights = {
        "predator": (7, "predator"),
        "blinder": (3, "predator"),
        "gardener": (2, "predator"),
        "normal": (1, "predator"),
    }

    def _patch_off_bots_list(entries: list) -> None:
        for entry in entries:
            if not isinstance(entry, dict):
                continue
            adv = entry.get("advantage")
            if isinstance(adv, dict) and "_value" in adv:
                adv["_value"] = 1
            init_r = entry.get("initialRadius")
            if isinstance(init_r, dict) and "_value" in init_r:
                iv = init_r["_value"]
                if isinstance(iv, dict):
                    for sk in ("A", "B", "Control", "default"):
                        if sk in iv:
                            iv[sk] = 63.2455532
                else:
                    init_r["_value"] = 63.2455532
            bt = str(entry.get("botType", {}).get("_value", ""))
            dw = entry.get("distWeight")
            ra = entry.get("respawnAs")
            w, resp = pro_weights.get(bt, (0, bt or "predator"))
            if isinstance(dw, dict) and "_value" in dw:
                dw["_value"] = w
            if isinstance(ra, dict) and "_value" in ra and resp:
                ra["_value"] = resp

    def _build_all_free_emojis(gc: dict | None) -> list:
        vp_map = {}
        if gc and isinstance(gc.get("Visual - Products"), list):
            for row in gc["Visual - Products"]:
                pid = str(row.get("productId", {}).get("_value", ""))
                vs = str(row.get("visualSource", {}).get("_value", ""))
                if pid and vs:
                    vp_map[pid] = vs
        official_emojis_cache = Path(r"c:\Users\Hudson\Downloads\io game recovery\official_emojis_cache")
        out = [
            {"id": {"_value": "emoji_default", "_type": 0}, "order": {"_value": 0, "_type": 1}, "visualSource": {"_value": "emoji_flash_tongue.png", "_type": 0}},
            {"id": {"_value": "emoji_scared", "_type": 0}, "order": {"_value": 10, "_type": 1}, "visualSource": {"_value": "emoji_scared.png", "_type": 0}},
        ]
        seen = {"emoji_default", "emoji_scared"}
        shop_emojis = gc.get("Shop - Emojis", []) if gc else []
        order = 20
        for row in shop_emojis:
            eid = str(row.get("id", {}).get("_value", ""))
            if not eid or eid in seen:
                continue
            vs = vp_map.get(eid, f"{eid}.png")
            stem = vs[:-4] if vs.lower().endswith(".png") else vs
            # Include ONLY real official emoji assets actually present in app_dir or official_emojis_cache (never placeholders)
            has_real = (
                (app_dir / vs).is_file()
                or (app_dir / f"{stem}-hd.png").is_file()
                or (official_emojis_cache.is_dir() and any((official_emojis_cache / f"{stem}{suf}.png").is_file() for suf in ("", "-hd", "-ipad", "-ipadhd")))
            )
            if not has_real:
                continue
            seen.add(eid)
            out.append({
                "id": {"_value": eid, "_type": 0},
                "order": {"_value": order, "_type": 1},
                "visualSource": {"_value": vs, "_type": 0},
            })
            order += 10
        return out

    slice_settings = app_dir / "Slice_Offline Mode - Settings.plist"
    if slice_settings.exists():
        with slice_settings.open("rb") as f:
            entries = plistlib.load(f)
        if isinstance(entries, list):
            _patch_off_settings_list(entries)
            with slice_settings.open("wb") as f:
                plistlib.dump(entries, f)
            print("[config] Patched Slice_Offline Mode - Settings.plist")

    slice_bots = app_dir / "Slice_Offline Mode - Bots.plist"
    if slice_bots.exists():
        with slice_bots.open("rb") as f:
            bot_entries = plistlib.load(f)
        if isinstance(bot_entries, list):
            _patch_off_bots_list(bot_entries)
            with slice_bots.open("wb") as f:
                plistlib.dump(bot_entries, f)
            print("[config] Patched Slice_Offline Mode - Bots.plist")

    slice_ftue = app_dir / "Slice_Default Settings - FTUE.plist"
    if slice_ftue.exists():
        with slice_ftue.open("rb") as f:
            ftue_entries = plistlib.load(f)
        if isinstance(ftue_entries, list):
            _patch_ftue_entries(ftue_entries)
            with slice_ftue.open("wb") as f:
                plistlib.dump(ftue_entries, f)
            print("[config] Patched Slice_Default Settings - FTUE.plist")

    for tp_name in ("Slice_Adventure - Token Periods.plist", "Slice_Seasons - Token Periods.plist"):
        tp_path = app_dir / tp_name
        if tp_path.exists():
            with tp_path.open("rb") as f:
                tp_entries = plistlib.load(f)
            if isinstance(tp_entries, list):
                _patch_token_periods(tp_entries)
                with tp_path.open("wb") as f:
                    plistlib.dump(_sanitize_for_plist(tp_entries), f, fmt=plistlib.FMT_BINARY)
                print(f"[config] Activated token periods in {tp_name}")

    game_cfg = app_dir / "GameConfiguration.json"
    if game_cfg.exists():
        data = json.loads(game_cfg.read_text(encoding="utf-8"))
        gc = data.get("gameConfig", {})
        for skey in (
            "Offline Mode - Settings",
            "Off. Solo Lev. Easy - Settings",
            "Off. Solo Levelling - Settings",
            "Offline Quest TLE - Settings",
            "Offline Zen Mode - Settings",
        ):
            off = gc.get(skey)
            if isinstance(off, list):
                _patch_off_settings_list(off)
        for tp_key in ("Adventure - Token Periods", "Seasons - Token Periods"):
            tp_list = gc.get(tp_key)
            if isinstance(tp_list, list):
                _patch_token_periods(tp_list)
        for bkey in ("Offline Mode - Bots", "Off. Solo Levelling - Bots", "Off. Solo Lev. Easy - Bots"):
            bl = gc.get(bkey)
            if isinstance(bl, list):
                _patch_off_bots_list(bl)
        ftue = gc.get("Default Settings - FTUE")
        if isinstance(ftue, list):
            _patch_ftue_entries(ftue)
        all_free_emojis = _build_all_free_emojis(gc)
        gc["Gameplay - Free Emojis"] = all_free_emojis
        fe_slice = app_dir / "Slice_Gameplay - Free Emojis.plist"
        if fe_slice.exists():
            with fe_slice.open("wb") as f:
                plistlib.dump(_sanitize_for_plist(all_free_emojis), f, fmt=plistlib.FMT_BINARY)
        flat_emojis = [
            {
                "id": str(row.get("id", {}).get("_value", "")),
                "order": int(row.get("order", {}).get("_value", 0)),
                "visualSource": str(row.get("visualSource", {}).get("_value", "")),
            }
            for row in all_free_emojis
        ]
        with (app_dir / "AgarAllEmojis.plist").open("wb") as f:
            plistlib.dump(flat_emojis, f, fmt=plistlib.FMT_BINARY)
        print(f"[config] Available official emotes in Gameplay - Free Emojis + AgarAllEmojis.plist: {len(all_free_emojis)}")
        game_cfg.write_text(json.dumps(data, separators=(",", ":")), encoding="utf-8")
        gc_plist = app_dir / "GameConfiguration.plist"
        with gc_plist.open("wb") as f:
            plistlib.dump(_sanitize_for_plist(data), f, fmt=plistlib.FMT_BINARY)
        print("[config] Patched GameConfiguration.json & wrote plain binary GameConfiguration.plist")

    val_map_path = app_dir / "ValueMap.json"
    if val_map_path.exists():
        vm_root = json.loads(val_map_path.read_text(encoding="utf-8"))
        vm = vm_root.get("valueMap")
        if isinstance(vm, dict):
            vm["k10_12_1"] = "YES"
            for bk in ("k13_0_1", "k13_0_2", "k13_0_3", "k13_0_4", "k13_0_12"):
                if bk in vm:
                    vm[bk] = 59.16079783
            for ck in ("k13_52_1", "k13_52_2", "k13_52_3", "k13_52_4", "k13_52_12"):
                if ck in vm:
                    vm[ck] = 1
            real_emoji_cap = max(2, len(gc.get("Gameplay - Free Emojis", [])) if isinstance(gc, dict) else 2)
            for ek in ("k13_49_1", "k13_49_2", "k13_49_3", "k13_49_4", "k13_49_12"):
                vm[ek] = real_emoji_cap
            val_map_path.write_text(json.dumps(vm_root, separators=(",", ":")), encoding="utf-8")
            val_plist_path = app_dir / "ValueMap.plist"
            with val_plist_path.open("wb") as f:
                plistlib.dump(_sanitize_for_plist(vm_root), f, fmt=plistlib.FMT_BINARY)
            print(f"[config] Patched ValueMap.json & wrote plain binary ValueMap.plist (k10_12_1=YES, baseRadius=59.16, shootCooldown=1, maxPriorityEmojis={real_emoji_cap})")


def _parse_cell_color_rgb(raw: str) -> int | None:
    s = (raw or "").strip()
    if s.startswith("0x") or s.startswith("0X"):
        s = s[2:]
    if len(s) == 8:
        try:
            v = int(s, 16)
            rgb = (v >> 8) & 0xFFFFFF
            if rgb != 0 and rgb != 0xFFFFFF and rgb != 0xF5F5F5:
                return rgb
        except ValueError:
            pass
    elif len(s) == 6:
        try:
            rgb = int(s, 16) & 0xFFFFFF
            if rgb != 0 and rgb != 0xFFFFFF and rgb != 0xF5F5F5:
                return rgb
        except ValueError:
            pass
    return None


def _compute_skin_border_rgb(img_path: Path) -> int:
    try:
        from PIL import Image
        with Image.open(img_path) as im:
            rgba = im.convert("RGBA").resize((64, 64))
            px = rgba.load()
            rim_bins: dict[tuple[int, int, int], list[float]] = {}
            body_bins: dict[tuple[int, int, int], list[float]] = {}
            for y in range(64):
                for x in range(64):
                    dx = x - 31.5
                    dy = y - 31.5
                    d2 = dx * dx + dy * dy
                    if d2 > 31.5 * 31.5:
                        continue
                    r, g, b, a = px[x, y]
                    if a < 128:
                        continue
                    sat = max(r, g, b) - min(r, g, b)
                    lum = max(r, g, b)
                    if lum < 18:
                        continue
                    key = (r >> 4, g >> 4, b >> 4)
                    w = 1.0 + (sat / 36.0) ** 1.4
                    if d2 >= 21.0 * 21.0:
                        ent = rim_bins.setdefault(key, [0.0, 0.0, 0.0, 0.0])
                        ent[0] += r * w
                        ent[1] += g * w
                        ent[2] += b * w
                        ent[3] += w
                    if sat >= 36:
                        ent = body_bins.setdefault(key, [0.0, 0.0, 0.0, 0.0])
                        ent[0] += r * w
                        ent[1] += g * w
                        ent[2] += b * w
                        ent[3] += w
            chosen = None
            if rim_bins:
                best_rim = max(rim_bins.values(), key=lambda v: v[3])
                best_body = max(body_bins.values(), key=lambda v: v[3]) if body_bins else None
                # If outer rim is dull grey/near-white but body has strong vibrant color, prefer vibrant body
                rr, rg, rb = best_rim[0] / best_rim[3], best_rim[1] / best_rim[3], best_rim[2] / best_rim[3]
                if (max(rr, rg, rb) - min(rr, rg, rb)) < 25 and best_body is not None:
                    chosen = best_body
                else:
                    chosen = best_rim
            elif body_bins:
                chosen = max(body_bins.values(), key=lambda v: v[3])
            if chosen and chosen[3] > 0.0:
                r = int(chosen[0] / chosen[3])
                g = int(chosen[1] / chosen[3])
                b = int(chosen[2] / chosen[3])
                # Slight rich border polish for very light tones without crushing midtones to mud
                if max(r, g, b) > 220 and min(r, g, b) > 170:
                    r, g, b = int(r * 0.85), int(g * 0.85), int(b * 0.85)
                elif max(r, g, b) < 55:
                    r = min(255, int(r * 1.35 + 16))
                    g = min(255, int(g * 1.35 + 16))
                    b = min(255, int(b * 1.35 + 16))
                r = max(0, min(255, r))
                g = max(0, min(255, g))
                b = max(0, min(255, b))
                return (r << 16) | (g << 8) | b
    except Exception:
        pass
    return 0x4C9AFF


def _apply_circular_aa_mask(img: "Image.Image", size: int = 256) -> "Image.Image":
    from PIL import Image, ImageDraw, ImageChops
    rgba = img.convert("RGBA")
    if rgba.size != (size, size):
        rgba = rgba.resize((size, size), Image.Resampling.LANCZOS)
    hi = size * 4
    mask_hi = Image.new("L", (hi, hi), 0)
    ImageDraw.Draw(mask_hi).ellipse((0, 0, hi - 1, hi - 1), fill=255)
    circle_mask = mask_hi.resize((size, size), Image.Resampling.LANCZOS)
    r, g, b, a = rgba.split()
    a = ImageChops.darker(a, circle_mask)
    return Image.merge("RGBA", (r, g, b, a))


def _normalize_circular_skin_png(path: Path) -> None:
    from PIL import Image
    try:
        im = Image.open(path).convert("RGBA")
        w, h = im.size
        if w < 16 or h < 16:
            return
        corners = [
            im.getpixel((0, 0))[3],
            im.getpixel((w - 1, 0))[3],
            im.getpixel((0, h - 1))[3],
            im.getpixel((w - 1, h - 1))[3],
        ]
        if max(corners) <= 20:
            bb = im.getbbox()
            if bb:
                x0, y0, x1, y1 = bb
                inset = min(x0, y0, w - x1, h - y1)
                if inset >= max(4, w // 32):
                    cw, ch = x1 - x0, y1 - y0
                    side = max(cw, ch)
                    sq = Image.new("RGBA", (side, side), (0, 0, 0, 0))
                    crop = im.crop((x0, y0, x1, y1))
                    sq.paste(crop, ((side - cw) // 2, (side - ch) // 2), crop)
                    im = sq
        out_img = _apply_circular_aa_mask(im, 256)
        out_img.save(path, "PNG")
    except Exception:
        pass


def _render_spine_preview(atlas_path: Path, png_path: Path, out_path: Path, prefer_lvl3: bool = False) -> bool:
    try:
        import re
        from PIL import Image, ImageDraw
        regions = []
        if atlas_path.is_file():
            lines = atlas_path.read_text(encoding="utf-8", errors="ignore").splitlines()
            cur_name = None
            xy = size = None
            rot = False
            for line in lines:
                s = line.strip()
                if not s:
                    cur_name = None
                    continue
                if not line.startswith(" ") and not line.startswith("\t") and ":" not in s:
                    cur_name = s
                    xy = size = None
                    rot = False
                elif s.startswith("rotate:"):
                    rot = ("true" in s.lower())
                elif s.startswith("xy:") and cur_name:
                    parts = [int(p.strip()) for p in s.split(":", 1)[1].split(",")]
                    if len(parts) == 2:
                        xy = tuple(parts)
                elif s.startswith("size:") and cur_name:
                    parts = [int(p.strip()) for p in s.split(":", 1)[1].split(",")]
                    if len(parts) == 2:
                        size = tuple(parts)
                        if xy is not None and size[0] >= 24 and size[1] >= 24:
                            regions.append((size[0] * size[1], cur_name, xy, size, rot))
        with Image.open(png_path) as sheet:
            sheet_rgba = sheet.convert("RGBA")
            if regions:
                def _score(item):
                    area, name, *_ = item
                    ln = name.lower().strip()
                    is_lvl2_art = bool(
                        re.search(r'(?:^|[_/\-])(?:2|3|02|03|b|c|v2|f2)$|(?:[a-z_])(?:2|3|v2|f2)$', ln)
                        or any(k in ln for k in ("lvl2", "lvl3", "evo"))
                    )
                    is_lvl1_art = bool(
                        re.search(r'(?:^|[_/\-])(?:1|01|a|v1|f1)$|(?:[a-z_])(?:1|v1|f1)$', ln)
                    ) and not is_lvl2_art
                    bonus = 3.0 if any(k in ln for k in ("head", "body", "base", "face", "skin", "core")) else 1.0
                    if prefer_lvl3:
                        bonus *= (8.0 if is_lvl2_art else (0.3 if is_lvl1_art else 1.0))
                    else:
                        bonus *= (8.0 if is_lvl1_art else (0.3 if is_lvl2_art else 1.0))
                    return area * bonus
                _, _, (rx, ry), (rw, rh), rrot = max(regions, key=_score)
                cw, ch = (rh, rw) if rrot else (rw, rh)
                crop = sheet_rgba.crop((rx, ry, min(sheet_rgba.width, rx + cw), min(sheet_rgba.height, ry + ch)))
                if rrot:
                    crop = crop.rotate(-90, expand=True)
            else:
                w, h = sheet_rgba.size
                side = min(w, h)
                crop = sheet_rgba.crop(((w - side) // 2, (h - side) // 2, (w + side) // 2, (h + side) // 2))
            bb = crop.getbbox()
            if bb:
                crop = crop.crop(bb)
            side = max(crop.width, crop.height, 1)
            canvas = Image.new("RGBA", (256, 256), (26, 30, 44, 255))
            scale = 256.0 / float(side)
            nw = max(1, int(round(crop.width * scale)))
            nh = max(1, int(round(crop.height * scale)))
            resized = crop.resize((nw, nh), Image.Resampling.LANCZOS)
            canvas.paste(resized, ((256 - nw) // 2, (256 - nh) // 2), resized)
            out_img = _apply_circular_aa_mask(canvas, 256)
            out_img.save(out_path, "PNG")
            return True
    except Exception:
        return False


def _extract_token_from_plist(app_dir: Path, plist_name: str, frame_name: str, out_name: str) -> bool:
    try:
        import re
        from PIL import Image
        plist_path = app_dir / plist_name
        if not plist_path.is_file():
            return False
        with plist_path.open("rb") as f:
            pl = plistlib.load(f)
        tex_name = pl.get("metadata", {}).get("realTextureFileName") or pl.get("metadata", {}).get("textureFileName")
        if not tex_name or not (app_dir / tex_name).is_file():
            return False
        fr = pl.get("frames", {}).get(frame_name)
        if not isinstance(fr, dict):
            return False
        rect_s = str(fr.get("textureRect") or fr.get("frame") or "")
        nums = [int(x) for x in re.findall(r"-?\d+", rect_s)]
        if len(nums) < 4:
            return False
        rx, ry, rw, rh = nums[0], nums[1], nums[2], nums[3]
        rotated = bool(fr.get("textureRotated") or fr.get("rotated"))
        with Image.open(app_dir / tex_name) as sheet:
            cw, ch = (rh, rw) if rotated else (rw, rh)
            crop = sheet.convert("RGBA").crop((rx, ry, min(sheet.width, rx + cw), min(sheet.height, ry + ch)))
            if rotated:
                crop = crop.rotate(-90, expand=True)
        bb = crop.getbbox()
        if bb:
            crop = crop.crop(bb)
        side = max(crop.width, crop.height, 1)
        canvas = Image.new("RGBA", (256, 256), (0, 0, 0, 0))
        scale = 236.0 / float(side)
        nw = max(1, int(round(crop.width * scale)))
        nh = max(1, int(round(crop.height * scale)))
        resized = crop.resize((nw, nh), Image.Resampling.LANCZOS)
        canvas.paste(resized, ((256 - nw) // 2, (256 - nh) // 2), resized)
        _apply_circular_aa_mask(canvas, 256).save(app_dir / out_name, "PNG")
        return True
    except Exception:
        return False


def _render_fallback_skin_badge(pid: str, out_path: Path) -> None:
    from PIL import Image, ImageDraw
    import hashlib
    h = hashlib.md5(pid.encode("utf-8")).digest()
    c1 = (60 + (h[0] % 160), 60 + (h[1] % 160), 60 + (h[2] % 160), 255)
    c2 = (max(20, c1[0] - 45), max(20, c1[1] - 45), max(20, c1[2] - 45), 255)
    img = Image.new("RGBA", (256, 256), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    d.ellipse((4, 4, 251, 251), fill=c2)
    d.ellipse((18, 18, 237, 237), fill=c1)
    d.ellipse((54, 48, 202, 196), fill=(255, 255, 255, 55))
    img.save(out_path, "PNG")


def _emoji_glyph_for_id(eid: str) -> tuple[str, tuple[int, int, int]]:
    s = eid.lower()
    mapping = [
        ("poop", ("💩", (120, 72, 32))),
        ("clown", ("🤡", (230, 60, 80))),
        ("tiger", ("🐯", (240, 145, 35))),
        ("cyber", ("🤖", (40, 185, 235))),
        ("grinch", ("😈", (65, 190, 75))),
        ("flower", ("🌸", (240, 120, 180))),
        ("easter", ("🐰", (180, 130, 230))),
        ("star", ("🤩", (245, 185, 35))),
        ("sunglass", ("😎", (45, 65, 110))),
        ("flamingo", ("🦩", (245, 105, 165))),
        ("dino", ("🦖", (75, 175, 75))),
        ("who", ("🤔", (145, 125, 220))),
        ("franky", ("🧟", (90, 170, 95))),
        ("turkey", ("🦃", (195, 95, 45))),
        ("santa", ("🎅", (215, 45, 45))),
        ("celebrat", ("🥳", (245, 155, 45))),
        ("carnival", ("🎭", (185, 75, 220))),
        ("spring", ("🦋", (90, 195, 130))),
        ("summer", ("☀️", (250, 185, 40))),
        ("pet", ("🐶", (200, 140, 80))),
        ("choco", ("🍫", (130, 75, 45))),
        ("pirate", ("🏴", (45, 55, 75))),
        ("matey", ("☠️", (65, 75, 95))),
        ("alien", ("👽", (75, 210, 115))),
        ("ghost", ("👻", (110, 135, 195))),
        ("pumpkin", ("🎃", (235, 115, 30))),
        ("hallow", ("🎃", (225, 95, 35))),
        ("heart", ("😍", (235, 65, 105))),
        ("love", ("🥰", (240, 85, 125))),
        ("kiss", ("😘", (235, 75, 130))),
        ("fire", ("🔥", (245, 95, 30))),
        ("flame", ("🔥", (245, 95, 30))),
        ("cool", ("😎", (50, 145, 235))),
        ("cry", ("😭", (65, 150, 235))),
        ("tear", ("😂", (65, 175, 240))),
        ("laugh", ("🤣", (245, 180, 35))),
        ("angry", ("😡", (225, 55, 45))),
        ("mad", ("🤬", (215, 45, 45))),
        ("skull", ("💀", (90, 95, 115))),
        ("king", ("👑", (240, 185, 35))),
        ("crown", ("👑", (240, 185, 35))),
        ("cat", ("🐱", (235, 165, 75))),
        ("dog", ("🐶", (195, 135, 75))),
        ("fox", ("🦊", (235, 115, 45))),
        ("unicorn", ("🦄", (220, 125, 245))),
        ("panda", ("🐼", (75, 85, 105))),
        ("dragon", ("🐉", (55, 175, 95))),
        ("frost", ("❄️", (75, 185, 245))),
        ("winter", ("⛄", (85, 175, 240))),
        ("ice", ("🧊", (85, 200, 245))),
        ("ninja", ("🥷", (55, 65, 95))),
        ("samurai", ("👹", (205, 55, 55))),
        ("valentine", ("💘", (240, 75, 135))),
        ("lunar", ("🏮", (225, 55, 45))),
        ("gold", ("🪙", (235, 185, 40))),
        ("money", ("🤑", (55, 185, 85))),
        ("rich", ("🤑", (55, 185, 85))),
        ("sleep", ("😴", (95, 125, 210))),
        ("wink", ("😉", (245, 190, 45))),
        ("shock", ("😱", (85, 135, 235))),
        ("scare", ("😱", (85, 135, 235))),
        ("mind", ("🤯", (235, 95, 55))),
        ("party", ("🎉", (215, 75, 235))),
        ("music", ("🎵", (165, 75, 235))),
        ("space", ("🚀", (65, 95, 210))),
        ("moon", ("🌙", (75, 95, 175))),
        ("robot", ("🤖", (85, 175, 215))),
        ("bee", ("🐝", (245, 195, 35))),
        ("frog", ("🐸", (75, 185, 75))),
        ("monkey", ("🐵", (175, 110, 60))),
        ("pig", ("🐷", (245, 145, 175))),
        ("cow", ("🐮", (135, 145, 165))),
        ("lion", ("🦁", (235, 155, 45))),
        ("shark", ("🦈", (65, 145, 215))),
        ("octo", ("🐙", (215, 85, 145))),
    ]
    for key, val in mapping:
        if key in s:
            return val
    import hashlib
    pool = ["😄", "😁", "😂", "🤩", "😜", "🥳", "🤯", "😎", "😈", "👾", "🔥", "⚡", "💎", "🌟", "👑", "🍀"]
    h = hashlib.md5(s.encode("utf-8")).digest()
    glyph = pool[h[0] % len(pool)]
    color = (70 + (h[1] % 155), 70 + (h[2] % 155), 70 + (h[3] % 155))
    return glyph, color


def _render_emoji_set(stem: str, app_dir: Path) -> int:
    from PIL import Image, ImageDraw, ImageFont
    official_emojis_cache = Path(r"c:\Users\Hudson\Downloads\io game recovery\official_emojis_cache")
    variants = (("", 144), ("-hd", 288), ("-ipad", 288), ("-ipadhd", 576))
    written = 0

    # 1. Prefer real cached official PNGs if present in official_emojis_cache
    cached_base = None
    for cand in (f"{stem}-ipadhd.png", f"{stem}-hd.png", f"{stem}.png"):
        p = official_emojis_cache / cand
        if p.is_file():
            cached_base = p
            break

    if cached_base is not None:
        with Image.open(cached_base) as src_im:
            base = src_im.convert("RGBA")
        for suf, sz in variants:
            exact = official_emojis_cache / f"{stem}{suf}.png"
            dst = app_dir / f"{stem}{suf}.png"
            if dst.exists():
                continue
            if exact.is_file():
                shutil.copy2(exact, dst)
            else:
                scaled = base if base.size == (sz, sz) else base.resize((sz, sz), Image.Resampling.LANCZOS)
                scaled.save(dst, "PNG")
            written += 1
        return written

    # 2. Full-bleed color-emoji fallback when CDN artwork is not present in original_ipa
    glyph, accent = _emoji_glyph_for_id(stem)
    font_path = r"C:\Windows\Fonts\seguiemj.ttf"
    has_font = os.path.isfile(font_path)
    base = Image.new("RGBA", (576, 576), (accent[0], accent[1], accent[2], 255))
    d = ImageDraw.Draw(base)
    if has_font:
        try:
            fnt = ImageFont.truetype(font_path, 430)
            d.text((288, 294), glyph, font=fnt, anchor="mm", embedded_color=True)
        except Exception:
            d.ellipse((150, 175, 220, 265), fill=(35, 40, 55, 255))
            d.ellipse((356, 175, 426, 265), fill=(35, 40, 55, 255))
            d.arc((150, 220, 426, 420), start=15, end=165, fill=(35, 40, 55, 255), width=26)
    for suf, sz in variants:
        dst = app_dir / f"{stem}{suf}.png"
        if dst.exists():
            continue
        scaled = base if sz == 576 else base.resize((sz, sz), Image.Resampling.LANCZOS)
        scaled.save(dst, "PNG")
        written += 1
    return written


def bundle_local_skins(app_dir: Path, skins_dir: Path) -> None:
    repo_root = Path(__file__).resolve().parent.parent
    official_cache_dir = Path(r"c:\Users\Hudson\Downloads\io game recovery\official_skins_cache")
    spine_cache_dir = official_cache_dir / "spine"
    orig_skins_zip = repo_root / "Build" / "orig_skins.zip"

    orig_zip_map: dict[int, bytes] = {}
    if orig_skins_zip.is_file():
        with zipfile.ZipFile(orig_skins_zip, "r") as zf:
            for n in zf.namelist():
                bn = Path(n).name
                if bn.startswith("skin_") and bn.endswith(".png"):
                    try:
                        orig_zip_map[int(bn[5:-4])] = zf.read(n)
                    except ValueError:
                        pass

    bundled_map: dict[str, str] = {}
    color_map: dict[str, int] = {}
    spine_skin_map: dict[str, str] = {}
    copied_cache = 0
    copied_zip = 0

    # Copy Spine assets first & render distinct Level-1/2 AND Level-3 256x256 circular preview PNGs
    spine_copied = 0
    spine_previews: dict[str, str] = {}
    spine_lvl3_previews: dict[str, str] = {}
    if spine_cache_dir.is_dir():
        for sf in spine_cache_dir.iterdir():
            if not sf.is_file():
                continue
            if sf.suffix.lower() not in (".png", ".atlas", ".json"):
                continue
            if sf.name == "SkinEffects.json" and (app_dir / sf.name).exists():
                continue
            shutil.copy2(sf, app_dir / sf.name)
            spine_copied += 1
        for sf in spine_cache_dir.glob("*.png"):
            stem = sf.stem
            if stem in ("SkinEffects", "MysterySkins_NTF_ShineEffect"):
                continue
            prev_name = f"{stem}_preview.png"
            if _render_spine_preview(spine_cache_dir / f"{stem}.atlas", sf, app_dir / prev_name, prefer_lvl3=False):
                spine_previews[stem] = prev_name
            lvl3_name = f"{stem}_lvl3_preview.png"
            if _render_spine_preview(spine_cache_dir / f"{stem}.atlas", sf, app_dir / lvl3_name, prefer_lvl3=True):
                spine_lvl3_previews[stem] = lvl3_name
        print(f"[spine] Bundled {spine_copied} Mystery Spine files & {len(spine_previews)} idle / {len(spine_lvl3_previews)} level-3 preview PNGs")

    # Extract standalone 256x256 Season & Adventure token sprites from HD atlases
    _extract_token_from_plist(app_dir, "seasons-hd.plist", "Token_Placeholder.png", "agar_token_season.png")
    _extract_token_from_plist(app_dir, "Adventure-hd.plist", "10thbirthday_token.png", "agar_token_adventure.png")

    # Map productId -> spineFileName from Visual - Prod. Spine Animations
    pid_to_spine_stem: dict[str, str] = {}
    spine_anim_plist = app_dir / "Slice_Visual - Prod. Spine Animations.plist"
    if spine_anim_plist.exists():
        with spine_anim_plist.open("rb") as f:
            anim_entries = plistlib.load(f)
        for e in anim_entries:
            pid = str(e.get("productId", {}).get("_value", ""))
            sfname = str(e.get("spineFileName", {}).get("_value", ""))
            if pid.startswith("skin_") and sfname and sfname not in ("SkinEffects", "MysterySkins_NTF_ShineEffect"):
                pid_to_spine_stem.setdefault(pid, sfname)

    lvl3_swap_map: dict[str, dict[str, str]] = {}
    eq_plist = app_dir / "Slice_Gameplay - Equippable Skins.plist"
    spine_fallback_badges = 0
    if eq_plist.exists():
        with eq_plist.open("rb") as f:
            entries = plistlib.load(f)
        for e in entries:
            gid = e.get("gameplayId", {}).get("_value")
            img = str(e.get("image", {}).get("_value", ""))
            pid = str(e.get("productId", {}).get("_value", ""))
            raw_cc = str(e.get("cellColor", {}).get("_value", ""))
            cc_rgb = _parse_cell_color_rgb(raw_cc)

            if img == "uses_spine" and pid:
                stem = pid_to_spine_stem.get(pid, "")
                if stem:
                    spine_skin_map[pid] = stem
                idle_prev = spine_previews.get(stem, "")
                lvl3_prev = spine_lvl3_previews.get(stem, idle_prev)
                if not idle_prev:
                    idle_prev = f"{pid}_preview.png"
                    lvl3_prev = idle_prev
                    _render_fallback_skin_badge(pid, app_dir / idle_prev)
                    spine_fallback_badges += 1
                prev_name = lvl3_prev if (pid.endswith("_level_3") and lvl3_prev) else idle_prev
                if pid.endswith("_level_3") and idle_prev and lvl3_prev:
                    lvl3_swap_map[pid] = {"idle": idle_prev, "lvl3": lvl3_prev}
                bundled_map[pid] = prev_name
                resolved_rgb = cc_rgb if cc_rgb is not None else _compute_skin_border_rgb(app_dir / prev_name)
                if resolved_rgb == 0x036200 or max((resolved_rgb >> 16) & 255, (resolved_rgb >> 8) & 255, resolved_rgb & 255) < 75:
                    resolved_rgb = _compute_skin_border_rgb(app_dir / prev_name)
                color_map[pid] = resolved_rgb
                if isinstance(e.get("cellColor"), dict):
                    e["cellColor"]["_value"] = f"0x{resolved_rgb:06X}00"
                if isinstance(e.get("image"), dict):
                    e["image"]["_value"] = prev_name
                continue

            if not img or not img.lower().endswith(".png") or img.startswith("grey_"):
                continue
            dst = app_dir / img
            cache_src = official_cache_dir / img
            copied_now = False
            if cache_src.is_file():
                shutil.copy2(cache_src, dst)
                _normalize_circular_skin_png(dst)
                copied_cache += 1
                copied_now = True
            elif gid is not None and int(gid) in orig_zip_map:
                dst.write_bytes(orig_zip_map[int(gid)])
                _normalize_circular_skin_png(dst)
                copied_zip += 1
                copied_now = True
            elif dst.is_file():
                _normalize_circular_skin_png(dst)
                copied_now = True

            if copied_now and pid:
                bundled_map[pid] = img
                is_vet = ("veteran" in pid.lower())
                bad_stock = cc_rgb in (None, 0x004F0F, 0x222222, 0x838383, 0x002C6C, 0x4E114E, 0x654217, 0x7C0001)
                resolved_rgb = cc_rgb if (is_vet and cc_rgb is not None and not bad_stock) else _compute_skin_border_rgb(dst)
                color_map[pid] = resolved_rgb
                if isinstance(e.get("cellColor"), dict):
                    e["cellColor"]["_value"] = f"0x{resolved_rgb:06X}00"

        with eq_plist.open("wb") as f:
            plistlib.dump(_sanitize_for_plist(entries), f, fmt=plistlib.FMT_BINARY)

        # Also replace uses_spine & sync vibrant cellColors in GameConfiguration.json & GameConfiguration.plist
        game_cfg_path = app_dir / "GameConfiguration.json"
        if game_cfg_path.exists():
            gc_root = json.loads(game_cfg_path.read_text(encoding="utf-8"))
            gc_eq = gc_root.get("gameConfig", {}).get("Gameplay - Equippable Skins")
            if isinstance(gc_eq, list):
                replaced_spine = 0
                synced_colors = 0
                for row in gc_eq:
                    if not isinstance(row, dict):
                        continue
                    rpid = str(row.get("productId", {}).get("_value", ""))
                    rimg = str(row.get("image", {}).get("_value", ""))
                    if rimg == "uses_spine" and rpid in bundled_map and isinstance(row.get("image"), dict):
                        row["image"]["_value"] = bundled_map[rpid]
                        replaced_spine += 1
                    if rpid in color_map and isinstance(row.get("cellColor"), dict):
                        row["cellColor"]["_value"] = f"0x{color_map[rpid]:06X}00"
                        synced_colors += 1
                game_cfg_path.write_text(json.dumps(gc_root, separators=(",", ":")), encoding="utf-8")
                with (app_dir / "GameConfiguration.plist").open("wb") as f:
                    plistlib.dump(_sanitize_for_plist(gc_root), f, fmt=plistlib.FMT_BINARY)
                print(f"[skins] Replaced {replaced_spine} uses_spine entries & synced {synced_colors} skin cellColors")

    free_plist = app_dir / "Slice_Gameplay - Free Skins.plist"
    if free_plist.exists():
        with free_plist.open("rb") as f:
            free_entries = plistlib.load(f)
        for e in free_entries:
            img = str(e.get("image", {}).get("_value", ""))
            sid = str(e.get("id", {}).get("_value", ""))
            if not img or not img.lower().endswith(".png") or img.startswith("grey_"):
                continue
            dst = app_dir / img
            cache_src = official_cache_dir / img
            if cache_src.is_file():
                shutil.copy2(cache_src, dst)
                _normalize_circular_skin_png(dst)
                copied_cache += 1
                if sid:
                    bundled_map[sid] = img
                    bundled_map[f"skin_{sid}"] = img
                    rgb = _compute_skin_border_rgb(dst)
                    color_map[sid] = rgb
                    color_map[f"skin_{sid}"] = rgb
            elif dst.is_file():
                _normalize_circular_skin_png(dst)
                if sid:
                    bundled_map[sid] = img
                    bundled_map[f"skin_{sid}"] = img
                    rgb = _compute_skin_border_rgb(dst)
                    color_map[sid] = rgb
                    color_map[f"skin_{sid}"] = rgb

    with (app_dir / "AgarBundledSkins.plist").open("wb") as f:
        plistlib.dump(bundled_map, f, fmt=plistlib.FMT_BINARY)
    with (app_dir / "AgarSkinColors.plist").open("wb") as f:
        plistlib.dump(color_map, f, fmt=plistlib.FMT_BINARY)
    with (app_dir / "AgarSpineSkinMap.plist").open("wb") as f:
        plistlib.dump(spine_skin_map, f, fmt=plistlib.FMT_BINARY)
    with (app_dir / "AgarLevel3SkinMap.plist").open("wb") as f:
        plistlib.dump(lvl3_swap_map, f, fmt=plistlib.FMT_BINARY)
    print(
        f"[skins] Bundled {copied_cache} official cache PNGs + {copied_zip} orig_zip + {spine_fallback_badges} spine badges "
        f"-> AgarBundledSkins={len(bundled_map)}, AgarSkinColors={len(color_map)}, AgarSpineSkinMap={len(spine_skin_map)}, Level3Swaps={len(lvl3_swap_map)}"
    )

    # Keep ONLY real official emoji assets actually present in official_emojis_cache or bundle (no fake fallback PNGs)
    official_emojis_cache = Path(r"c:\Users\Hudson\Downloads\io game recovery\official_emojis_cache")
    if official_emojis_cache.is_dir():
        vp_plist = app_dir / "Slice_Visual - Products.plist"
        if vp_plist.exists():
            with vp_plist.open("rb") as f:
                vp_entries = plistlib.load(f)
            emoji_copied = 0
            for e in vp_entries:
                pid = str(e.get("productId", {}).get("_value", ""))
                vs = str(e.get("visualSource", {}).get("_value", ""))
                if not pid.startswith("emoji_") or not vs.lower().endswith(".png"):
                    continue
                stem = vs[:-4]
                for suf in ("", "-hd", "-ipad", "-ipadhd"):
                    src = official_emojis_cache / f"{stem}{suf}.png"
                    dst = app_dir / f"{stem}{suf}.png"
                    if src.is_file() and not dst.exists():
                        shutil.copy2(src, dst)
                        emoji_copied += 1
            print(f"[emojis] Copied {emoji_copied} real cached emoji PNGs")


def build_ipa(source_app: Path, dylib_path: Path, out_ipa: Path) -> None:
    if not source_app.is_dir():
        raise FileNotFoundError(f"Source app bundle not found: {source_app}")
    if not dylib_path.is_file():
        raise FileNotFoundError(f"Dylib not found: {dylib_path}")

    with tempfile.TemporaryDirectory() as tmpdir:
        staged_payload = Path(tmpdir) / "Payload"
        staged_app = staged_payload / source_app.name
        staged_payload.mkdir(parents=True, exist_ok=True)

        def ignore_entries(directory: str, names: list[str]) -> list[str]:
            ignored = []
            for n in names:
                if n in ("agar.io.i64", "SC_Info", "_CodeSignature", ".DS_Store"):
                    ignored.append(n)
            return ignored

        print(f"[stage] Copying {source_app} -> {staged_app}")
        shutil.copytree(source_app, staged_app, ignore=ignore_entries, symlinks=True)

        frameworks_dir = staged_app / "Frameworks"
        frameworks_dir.mkdir(exist_ok=True)
        shutil.copy2(dylib_path, frameworks_dir / "libAgarParity.dylib")
        print(f"[dylib] Copied {dylib_path.name} -> Frameworks/libAgarParity.dylib")

        repo_root = Path(__file__).resolve().parent.parent
        macro_heic = repo_root / "Assets.xcassets" / "macro.imageset" / "Image Asset.heic"
        if macro_heic.is_file():
            shutil.copy2(macro_heic, staged_app / "AgarMacroButton.heic")
            print("[assets] Copied Swift parity macro icon -> AgarMacroButton.heic")
        mod_btn_heic = repo_root / "Assets.xcassets" / "Mod Menu Assets" / "mod-menu-btn.imageset" / "Image Asset.heic"
        if mod_btn_heic.is_file():
            shutil.copy2(mod_btn_heic, staged_app / "AgarModMenuBtn.heic")
            print("[assets] Copied Swift parity mod menu icon -> AgarModMenuBtn.heic")

        exe_path = staged_app / "agar.io"
        inject_load_dylib(exe_path)
        patch_offline_binary_guards(exe_path)
        patch_offline_configs(staged_app)
        bundle_local_skins(staged_app, Path(__file__).resolve().parent.parent / "Resources" / "AgarAssets" / "Skins")

        out_ipa.parent.mkdir(parents=True, exist_ok=True)
        tmp_ipa = out_ipa.with_suffix(".ipa.tmp")
        print(f"[zip] Writing {out_ipa} ...")
        with zipfile.ZipFile(tmp_ipa, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
            for root, dirs, files in os.walk(staged_payload):
                root_p = Path(root)
                for d in dirs:
                    dp = root_p / d
                    if dp.is_symlink():
                        arc = dp.relative_to(tmpdir).as_posix()
                        zi = zipfile.ZipInfo(arc)
                        zi.create_system = 3
                        zi.external_attr = 0xA1ED0000
                        zf.writestr(zi, os.readlink(dp))
                for f in files:
                    fp = root_p / f
                    arc = fp.relative_to(tmpdir).as_posix()
                    raw_bytes = fp.read_bytes()
                    is_macho = len(raw_bytes) >= 4 and raw_bytes[:4] in (
                        b"\xcf\xfa\xed\xfe",
                        b"\xfe\xed\xfa\xcf",
                        b"\xca\xfe\xba\xbe",
                        b"\xbe\xba\xfe\xca",
                    )
                    zi = zipfile.ZipInfo.from_file(fp, arcname=arc)
                    zi.create_system = 3
                    mode = 0o100755 if (is_macho or arc == "Payload/agar.io.app/agar.io" or arc.endswith(".dylib")) else 0o100644
                    zi.external_attr = mode << 16
                    zf.writestr(zi, raw_bytes, compress_type=zipfile.ZIP_DEFLATED)

        if out_ipa.exists():
            out_ipa.unlink()
        tmp_ipa.replace(out_ipa)
        print(f"[done] Built {out_ipa} ({out_ipa.stat().st_size / (1024*1024):.2f} MB)")


def main() -> None:
    parser = argparse.ArgumentParser(description="Build unsigned sideloadable AgarioOriginalMod.ipa")
    parser.add_argument(
        "--app",
        default=r"c:\Users\Hudson\Downloads\io game recovery\original_ipa\Payload\agar.io.app",
        help="Path to decrypted agar.io.app directory (read-only)",
    )
    parser.add_argument("--dylib", required=True, help="Path to compiled libAgarParity.dylib (arm64)")
    parser.add_argument(
        "--out",
        default=r"c:\Users\Hudson\Downloads\io game recovery\AgarioOriginalMod-unsigned.ipa",
        help="Output .ipa file path",
    )
    args = parser.parse_args()
    build_ipa(Path(args.app), Path(args.dylib), Path(args.out))


if __name__ == "__main__":
    main()

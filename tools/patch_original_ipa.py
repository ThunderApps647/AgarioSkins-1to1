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


def patch_offline_binary_guards(binary_path: Path) -> None:
    """Patch sub_1001A0F54 -> mov w0, #0; ret and bypass GameConfiguration/ValueMap decrypt @ 0x1c42e4."""
    data = bytearray(binary_path.read_bytes())

    off = 0x1A0F54
    expected_prologue = struct.pack("<II", 0xA9BE4FF4, 0xA9017BFD)
    patched_stub = struct.pack("<II", 0x52800000, 0xD65F03C0)
    current = bytes(data[off : off + 8])
    if current == patched_stub:
        print("[patch] sub_1001A0F54 already patched")
    elif current == expected_prologue:
        data[off : off + 8] = patched_stub
        print("[patch] Patched sub_1001A0F54 (0x1a0f54) -> mov w0, #0; ret")
    else:
        raise RuntimeError(f"Unexpected bytes at 0x{off:x}: {current.hex()}")

    dec_off = 0x1C42E4
    expected_dec = struct.pack("<I", 0x910143E0)  # add x0, sp, #0x50
    bypass_dec = struct.pack("<I", 0x1400000F)    # b #0x1001c4320
    cur_dec = bytes(data[dec_off : dec_off + 4])
    if cur_dec == bypass_dec:
        print("[patch] 0x1c42e4 decrypt bypass already patched")
    elif cur_dec == expected_dec:
        data[dec_off : dec_off + 4] = bypass_dec
        print("[patch] Patched 0x1c42e4 -> b #0x1001c4320 (plain plist loader)")
    else:
        raise RuntimeError(f"Unexpected bytes at 0x{dec_off:x}: {cur_dec.hex()}")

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
                elif k == "botRelativeSizeAdvantage":
                    v["_value"] = 1.0
                elif k == "maxDecayRateForBots":
                    v["_value"] = 0.99922
                elif k == "maxBotsInArena":
                    v["_value"] = 45
                elif k == "startingPopulationSize":
                    v["_value"] = 25

    def _patch_off_bots_list(entries: list) -> None:
        for entry in entries:
            if not isinstance(entry, dict):
                continue
            adv = entry.get("advantage")
            if isinstance(adv, dict) and "_value" in adv:
                adv["_value"] = 1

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

    game_cfg = app_dir / "GameConfiguration.json"
    if game_cfg.exists():
        data = json.loads(game_cfg.read_text(encoding="utf-8"))
        gc = data.get("gameConfig", {})
        off = gc.get("Offline Mode - Settings")
        if isinstance(off, list):
            _patch_off_settings_list(off)
        for bkey in ("Offline Mode - Bots", "Off. Solo Levelling - Bots", "Off. Solo Lev. Easy - Bots"):
            bl = gc.get(bkey)
            if isinstance(bl, list):
                _patch_off_bots_list(bl)
        ftue = gc.get("Default Settings - FTUE")
        if isinstance(ftue, list):
            _patch_ftue_entries(ftue)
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
            for ck in ("k13_52_1", "k13_52_2", "k13_52_3", "k13_52_4", "k13_52_12"):
                if ck in vm:
                    vm[ck] = 1
            val_map_path.write_text(json.dumps(vm_root, separators=(",", ":")), encoding="utf-8")
            val_plist_path = app_dir / "ValueMap.plist"
            with val_plist_path.open("wb") as f:
                plistlib.dump(_sanitize_for_plist(vm_root), f, fmt=plistlib.FMT_BINARY)
            print("[config] Patched ValueMap.json & wrote plain binary ValueMap.plist (k10_12_1=YES, shootCooldown=1)")


def bundle_local_skins(app_dir: Path, skins_dir: Path) -> None:
    eq_plist = app_dir / "Slice_Gameplay - Equippable Skins.plist"
    if not eq_plist.exists() or not skins_dir.is_dir():
        return
    with eq_plist.open("rb") as f:
        entries = plistlib.load(f)
    copied = 0
    bundled_map: dict[str, str] = {}
    for e in entries:
        gid = e.get("gameplayId", {}).get("_value")
        img = e.get("image", {}).get("_value")
        pid = e.get("productId", {}).get("_value")
        if gid is None or not img:
            continue
        src = skins_dir / f"skin_{gid}.png"
        dst = app_dir / img
        if src.is_file():
            if not dst.exists():
                shutil.copy2(src, dst)
                copied += 1
            if pid:
                bundled_map[str(pid)] = str(img)
    map_plist = app_dir / "AgarBundledSkins.plist"
    with map_plist.open("wb") as f:
        plistlib.dump(bundled_map, f, fmt=plistlib.FMT_BINARY)
    print(f"[skins] Bundled {copied} classic skin PNGs + wrote AgarBundledSkins.plist ({len(bundled_map)} entries)")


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

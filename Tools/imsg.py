"""Ask Outlook 97's own MAPI (IMsg: MAPI32.DLL's OpenIMsgOnIStg, run in WindowsHarness) about every .msg file in
Tests/MsgReaderTests/Resources, and write what it reports beside each file as <name>.imsg.json, in the form of
PstReader's Tools/Outlook97/mspst.py (Store.dump_msg), for Outlook97ImsgTests. The files in outlook97, which Outlook 97
saved itself, are left as PstReader's generate.py wrote them.

From a MsgReader checkout with PstReader and WindowsHarness checked out beside it (PSTREADER and HARNESS point
elsewhere):

    ../WindowsHarness/.venv/bin/python -I Tools/imsg.py

mspst.py was written for the ANSI files Outlook 97 saves; Imsg adds the Unicode cases other programs' files have:
PT_MV_UNICODE, and PT_UNICODE values too big for GetProps (read through OpenProperty)."""

import json
import os
import struct
import sys
import traceback

HERE = os.path.dirname(os.path.abspath(__file__))
PSTREADER = os.environ.get("PSTREADER", os.path.join(HERE, "..", "..", "PstReader"))
os.environ.setdefault("HARNESS", os.path.join(HERE, "..", "..", "WindowsHarness"))
sys.path.insert(0, os.path.join(os.path.abspath(PSTREADER), "Tools", "Outlook97"))
import mspst  # noqa: E402

PT_UNICODE, PT_MV_UNICODE, PT_ERROR = 0x001F, 0x101F, 0x000A


def wstr(emu, p: int) -> str:
    out = bytearray()
    while True:
        c = emu.read(p, 2)
        if c == b"\0\0":
            return out.decode("utf-16-le", "replace")
        out += c
        p += 2


class Imsg(mspst.Store):
    def read_values(self, p_props, count, obj=None):
        emu = self.emu
        extra, keep = {}, []
        for i in range(count):
            at = p_props + 16 * i
            tag = emu.u32(at)
            kind = tag & 0xFFFF
            lo, hi = struct.unpack("<II", emu.read(at + 8, 8))
            if kind == PT_UNICODE:
                extra[f"{tag:08X}"] = wstr(emu, lo)
            elif kind == PT_MV_UNICODE:
                extra[f"{tag:08X}"] = [wstr(emu, emu.u32(hi + 4 * j)) for j in range(lo)]
            elif kind == PT_ERROR and lo == mspst.MAPI_E_NOT_ENOUGH_MEMORY and obj is not None:
                # Too big for GetProps: mspst.py tries PT_STRING8 and PT_BINARY; try PT_UNICODE first.
                data = self.read_stream(obj, (tag & 0xFFFF0000) | PT_UNICODE)
                if data is not None:
                    extra[f"{(tag & 0xFFFF0000) | PT_UNICODE:08X}"] = data.decode("utf-16-le", "replace").rstrip("\0")
                else:
                    keep.append(i)
            else:
                keep.append(i)
        # mspst.py's own reading for the rest, from a copy of the array holding just them
        values = {}
        if keep:
            copy = emu.alloc(16 * len(keep))
            for n, i in enumerate(keep):
                emu.write(copy + 16 * n, emu.read(p_props + 16 * i, 16))
            values = super().read_values(copy, len(keep), obj)
        values.update(extra)
        return dict(sorted(values.items()))


def main(root: str) -> None:
    paths = sorted(os.path.join(d, f) for d, _, fs in os.walk(root) for f in fs if f.lower().endswith(".msg"))
    imsg = Imsg()
    done = failed = 0
    for path in paths:
        out = path[:-4] + ".imsg.json"
        if os.path.exists(out) and "/outlook97/" in path:
            continue  # the committed ones, from Outlook 97's own Save As
        try:
            result = imsg.dump_msg(open(path, "rb").read())
            with open(out, "w") as f:
                json.dump(result, f, indent=1, ensure_ascii=False)
                f.write("\n")
            done += 1
            print("ok  ", os.path.relpath(path, root), file=sys.stderr)
        except Exception as e:  # noqa: BLE001
            failed += 1
            print("FAIL", os.path.relpath(path, root), f"{type(e).__name__}: {e}", file=sys.stderr)
            if os.environ.get("TRACE"):
                traceback.print_exc()
    print(f"{done} written, {failed} failed", file=sys.stderr)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "Tests", "MsgReaderTests", "Resources"))

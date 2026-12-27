"""Verify package layout, linked CPU and deployment metadata before distribution.
This inspects the unsigned single-slice IPA. It is not an installation/signature test.
"""
import pathlib
import plistlib
import struct
import sys
import zipfile

PROFILES = {"ios2": (6, "2.0", "2.0"), "ipad1": (9, "3.2.1", "4.3"),
            "armv7": (9, "3.2.1", "4.3"),
            "iphone4": (9, "4.3", "4.3")}
ROOT = "Payload/OldChat.app/"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def version(text):
    a, b, c = (list(map(int, text.split('.'))) + [0])[:3]
    return a << 16 | b << 8 | c


def check(profile, path):
    subtype, minimum, sdk = PROFILES[profile]
    with zipfile.ZipFile(path) as z:
        files = z.namelist()
        require(len(files) == len(set(files)) and z.testzip() is None, "invalid ZIP")
        for name in files:
            require(name == "Payload/" or (name.startswith(ROOT) and
                    (name == ROOT or '/' not in name[len(ROOT):]) and
                    (name == ROOT or name.endswith(('.png', '/Info.plist', '/OldChat')))),
                    "unexpected package path " + name)
        meta = plistlib.loads(z.read(ROOT + "Info.plist"))
        require(meta.get("CFBundleIdentifier") == "local.adkatel.oldchat2", "bundle ID")
        require(meta.get("MinimumOSVersion") == minimum, "plist deployment target")
        require(meta.get("UIDeviceFamily", [1]) == [1], "expected phone layout")
        require((subtype == 9) == ("armv7" in meta.get("UIRequiredDeviceCapabilities", [])), "capability")
        for name in ("Icon.png", "MiniSeal.png", "VideoPlay.png", "PacketHeader.png"):
            require(z.read(ROOT + name).startswith(b"\x89PNG\r\n\x1a\n"), name)
        binary = z.read(ROOT + meta["CFBundleExecutable"])
    magic, cpu, sub, kind, count, size, _ = struct.unpack_from("<7I", binary)
    require((magic, cpu, sub & 0xffffff, kind) == (0xfeedface, 12, subtype, 2), "CPU")
    pos, target, slot = 28, None, None
    for _ in range(count):
        cmd, length = struct.unpack_from("<II", binary, pos)
        require(length >= 8 and pos + length <= 28 + size, "Mach-O load command")
        if cmd == 0x25:
            target = struct.unpack_from("<II", binary, pos + 8)
        if cmd == 0x1d:
            slot = struct.unpack_from("<II", binary, pos + 8)
        if cmd in (0xc, 0x80000018):
            start = struct.unpack_from("<I", binary, pos + 8)[0]
            lib = binary[pos+start:pos+length].split(b"\0", 1)[0]
            require(lib.startswith((b"/usr/lib/", b"/System/Library/Frameworks/")), "non-system dylib")
        pos += length
    require(pos == 28 + size, "load command size")
    require(target == (version(minimum), version(sdk)), "linked min/sdk " + repr(target))
    require(slot and sum(slot) <= len(binary) and slot[1] >= 8192, "signature allocation")
    print("PASS", profile, meta["CFBundleVersion"], "min", minimum, "sdk", sdk,
          "ARMv7" if subtype == 9 else "ARMv6", pathlib.Path(path).name)


if __name__ == "__main__":
    check(*sys.argv[1:])

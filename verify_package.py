"""Verify package layout, linked CPU and deployment metadata before distribution.
Checks linker output or the local application identity. Does not test OS acceptance.
"""
import hashlib
import pathlib
import plistlib
import struct
import sys
import zipfile

PROFILES = {"ios2": (6, "2.0", "2.0"), "ipad1": (9, "3.2.1", "4.3"),
            "armv7": (9, "3.0", "4.3"),
            "iphone4": (9, "4.3", "4.3")}
ROOT = "Payload/OldChat.app/"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def version(text):
    a, b, c = (list(map(int, text.split('.'))) + [0])[:3]
    return a << 16 | b << 8 | c


def check_local_identity(code, envelope, info, bundle):
    magic, total, count = struct.unpack_from(">3I", envelope)
    require(magic == 0xfade0cc0 and total <= len(envelope) and count == 3, "signature header")
    blobs = {}
    for index in range(count):
        which, pos = struct.unpack_from(">II", envelope, 12+8*index)
        kind, size = struct.unpack_from(">II", envelope, pos)
        require(size >= 8 and pos + size <= total and
                {0: 0xfade0c02, 2: 0xfade0c01, 5: 0xfade7171}.get(which) == kind, "signature structure")
        blobs[which] = envelope[pos:pos+size]
    require(plistlib.loads(blobs[5][8:]) == {"application-identifier": bundle}, "unexpected entitlement")
    directory = blobs[0]
    start, ident, special, pages, limit = struct.unpack_from(">5I", directory, 16)
    require(limit == len(code) and special == 5 and pages == (limit+4095)//4096, "code directory size")
    require(directory[ident:].split(b'\0', 1)[0] == bundle.encode(), "executable identity")
    for slot, data in [(1, info), (2, blobs[2]), (5, blobs[5])]:
        pos = start - 20*slot
        require(directory[pos:pos+20] == hashlib.sha1(data).digest(), "metadata seal")
    for index in range(pages):
        pos = start + 20*index
        require(directory[pos:pos+20] == hashlib.sha1(code[4096*index:4096*(index+1)]).digest(), "code seal")
    print("PASS local application identity", bundle, pages, "pages")


def check(profile, path, *, require_identity=False):
    subtype, minimum, sdk = PROFILES[profile]
    with zipfile.ZipFile(path) as z:
        files = z.namelist()
        require(len(files) == len(set(files)) and z.testzip() is None, "invalid ZIP")
        for name in files:
            require(name == "Payload/" or (name.startswith(ROOT) and
                    (name == ROOT or '/' not in name[len(ROOT):]) and
                    (name == ROOT or name.endswith(('.png', '/Info.plist', '/OldChat')))),
                    "unexpected package path " + name)
        info = z.read(ROOT + "Info.plist")
        meta = plistlib.loads(info)
        require(meta.get("CFBundleIdentifier") == "local.adkatel.oldchat2", "bundle ID")
        require(meta.get("MinimumOSVersion") == minimum, "plist deployment target")
        if version(meta["CFBundleVersion"]) >= version("1.0.0"):
            short = meta["CFBundleShortVersionString"]
            abi = "armv6" if subtype == 6 else "armv7"
            require(meta.get("OCDisplayVersion") == short + "-" + abi, "display version")
            major, minor, patch = (list(map(int, short.split("."))) + [0])[:3]
            require(meta["CFBundleVersion"] == f"{major}.{minor}.{patch * 10 + int(abi[-1])}", "build version")
        family = meta.get("UIDeviceFamily", [1])
        require(family in ([1], [1, 2]), "unknown device families")
        if subtype == 6:
            require(family == [1], "legacy phone layout")
        elif version(meta["CFBundleVersion"]) >= version("0.4.108"):
            require(family == [1, 2], "expected iPad and phone support")
        if subtype == 9 and version(meta["CFBundleVersion"]) >= version("0.4.109"):
            require(set(meta["UISupportedInterfaceOrientations~ipad"]) ==
                    {"UIInterfaceOrientation"+s for s in ("Portrait", "PortraitUpsideDown",
                                                         "LandscapeLeft", "LandscapeRight")}, "iPad rotation")
            require(meta["UISupportedInterfaceOrientations"] == ["UIInterfaceOrientationPortrait"], "phone rotation")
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
    require(slot and sum(slot) <= len(binary) and slot[1] > 0, "signature allocation")
    offset, length = slot
    envelope = binary[offset:offset+length]
    if any(envelope):
        check_local_identity(binary[:offset], envelope, info, meta["CFBundleIdentifier"])
    else:
        require(not require_identity, "ARMv7 test package is missing its app identity. Run prepare_armv7.py.")
        require(length >= 8192, "reserved signature space")
    print("PASS", profile, meta["CFBundleVersion"], "min", minimum, "sdk", sdk,
          "ARMv7" if subtype == 9 else "ARMv6", pathlib.Path(path).name)


if __name__ == "__main__":
    check(*sys.argv[1:])

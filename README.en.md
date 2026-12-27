# OldChat iOS2 Client (Beta)

[中文](README.md)

> **Beta**  
> This project is still under development and hardware verification. Features, protocol compatibility and stability may change. Back up device data before upgrading, and avoid using this client as the only access point for an important account.

A native iPhone OS 2 port of the OldChat client, based on the protocol and implementation of [ningweb1145/oldchat-ios](https://github.com/ningweb1145/oldchat-ios). It is written with UIKit 2 and targets ARMv6 and ARMv7 devices.

## Download

Current version: `0.4.107-beta`. Both packages are unsigned IPAs and require a jailbroken device with an appropriate signing/installation method.

| Architecture | Devices | Minimum OS | Package |
|---|---|---|---|
| ARMv6 | iPhone 2G, iPhone 3G, iPod touch 1G, iPod touch 2G | iPhone OS 2.0 | [OldChat2-0.4.107-armv6-beta.ipa](https://github.com/ADkatel/oldchat-ios2/releases/download/v0.4.107-beta/OldChat2-0.4.107-armv6-beta.ipa) |
| ARMv7 | iPhone 4 (iPhone3,1/3,2/3,3), iPad 1 (iPad1,1, compatibility mode) | iOS 3.2.1 | [OldChat2-0.4.107-armv7-beta.ipa](https://github.com/ADkatel/oldchat-ios2/releases/download/v0.4.107-beta/OldChat2-0.4.107-armv7-beta.ipa) |

Checksums:

- ARMv6 SHA256: `84786618c85b80f913caf23bba3ca997a13b09b7aed93af67c8ecaec8cabb232`
- ARMv7 SHA256: `745c7edef137afe58929d20ee22f258f36146411db27b777c5f3280a9cfa859e`
- Or download [SHA256SUMS.txt](https://github.com/ADkatel/oldchat-ios2/releases/download/v0.4.107-beta/SHA256SUMS.txt).

The ARMv7 package requires iOS 3.2.1 or newer and does not target iOS 3.0–3.2.0. Other devices and firmware versions remain untested.

## Verification status

- Both `0.4.107` ARMv6 and ARMv7 packages pass build and package-structure checks.
- The ARMv6 `0.4.107` package has only been checked offline; on-device startup has not yet been confirmed.
- The ARMv7 `0.4.107` package was installed as an in-place upgrade on iPhone 4 (iOS 4.3) and iPad 1 (iOS 3.2.1), and the installed version was read back. Startup and performance still need verification.
- The previous `0.4.106` build was confirmed to launch on both ARMv7 devices.

## Features

- Native UIKit 2 interface, with no SwiftUI or WebView; fixed 320 × 480 portrait layout.
- Login and keychain-backed session; messages, groups, contacts, friend requests, Moments and the Discover page.
- Text, quotes, recalls, system messages, images, static stickers, files, voice messages and limited mini-program cards.
- Local SQLite history cache, paging, foreground synchronisation, incremental watermarks and request deduplication.
- Themes, settings, cache management and chat export.

Beta feature coverage changes between commits. Some entries are display-only; refer to the source and later commits for current coverage.

## Installation

Both IPAs are unsigned:

- **ARMv6 devices:** use [appinstall-ios2](https://github.com/ADkatel/appinstall-ios2) for ad-hoc signing and installation.
- **ARMv7 devices:** use an appropriate jailbreak-compatible signing/installation method for the device. This repository does not include an ARMv7 installer.

Back up application data before installing. The client connects to the OldChat service using a fixed server address and Noise public key; if the upstream service changes, the source must be updated and the client rebuilt.

## Build

The build environment is Linux (verified on Debian) and requires:

- Clang 19;
- cctools and the `arm-apple-darwin9` toolchain;
- iPhoneOS 2.0 and iPhoneOS 4.3 SDKs;
- Python 3;
- a compatible C standard library and cctools header environment.

The SDKs and toolchain are not included. `build.sh` looks for the toolchain and SDKs under `~/ios2` by default; the root can also be supplied through `OC_TOOLCHAIN_ROOT`.

```text
bash build.sh ios2     # ARMv6, minimum iPhone OS 2.0
bash build.sh armv7    # ARMv7, minimum iOS 3.2.1
bash build.sh all      # build both packages
```

Outputs are `OldChat2.ipa` (ARMv6) and `OldChat2-armv7.ipa` (ARMv7). Set `OC_CHECKS=1` to also build the test programs. `verify_package.py` checks architecture, deployment targets, package structure and signature-allocation space after packaging.

## Repository layout

```text
main.m                   main interface and application logic
*.inc                    feature modules (messages, contacts, settings, Moments, themes, etc.)
Wire.m /.h               Noise-encrypted transport
HistoryStore.m /.h       SQLite history cache and paging
MiniNotes/               Lua mini-program runtime and packing script
vendor/                  Monocypher, cJSON, Lua 5.4 and their licenses
Cards/                   interface image assets
build.sh                 build script
verify_package.py        IPA structure and architecture validation
```

## Known limitations

- Beta stage: some features, error paths and device combinations remain unverified.
- Classic iPhone OS 2 applications have no modern background tasks. This client synchronises mainly in the foreground and does not receive messages after the process exits.
- The server address and public key are fixed in the source. A server migration requires a source update and rebuild.
- ARMv6 and ARMv7 target different OS/device ranges; no generic ARMv7 installer is included here.
- Some modern emoji, media scopes and protocol extensions are display-only or limited.
- Keep a rollback build and a device-data backup before upgrading.

## iOS 12 version

For newer legacy devices, upstream provides a UIKit variant targeting iOS 12:

- [OldChat for iOS 12 (UIKit, ios12 branch)](https://github.com/ningweb1145/oldchat-ios/tree/ios12)
- [Upstream repository and releases](https://github.com/ningweb1145/oldchat-ios/releases)

The iOS 12 build is maintained upstream. This repository targets iPhone OS 2; both clients use the same protocol and service.

## Support and thanks

Thanks to [ningweb1145](https://github.com/ningweb1145) and the upstream contributors. The OldChat protocol, API documentation and parts of the implementation come from `oldchat-ios`; this iPhone OS 2 port would not have been possible without the upstream open-source work.

This is an unofficial port. Compatibility, build tooling and testing follow the state of this repository. For iOS 12 devices, use the upstream `ios12` branch and support the upstream project.

## Credits and license

- Upstream project: [ningweb1145/oldchat-ios](https://github.com/ningweb1145/oldchat-ios) (MIT)
- API documentation: <https://oc.mcl0.cn/api-docs>
- Third-party licenses: `vendor/LICENCE.md`, `vendor/LICENSE` and `vendor/lua54/`
- This project is released under the MIT License; see [LICENSE](LICENSE). Upstream copyright belongs to ningweb1145.

iOS 2 port and maintenance: ADkatel. Portions of the code and documentation were produced with AI assistance.

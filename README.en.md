# OldChat iOS2 Client (Beta)

[中文](README.md)

> **Beta**  
> This project is still under development and hardware verification. Features, protocol compatibility and stability may change. Back up device data before upgrading, and avoid using this client as the only access point for an important account.

A native iPhone OS 2 OldChat client. Protocol and API references come from the public documentation of the [official OldChat website](https://oc.mcl0.cn/) and OldChat community materials. It is written with UIKit 2 and targets ARMv6 and ARMv7 devices.

## Download

Current version: `0.5.1-beta`. Both packages use a local test signature (`application-identifier=local.adkatel.oldchat2`) and require a jailbroken device with an appropriate installation method.

| Architecture | Devices | Minimum OS | Package |
|---|---|---|---|
| ARMv6 | iPhone 2G, iPhone 3G, iPod touch 1G, iPod touch 2G | iPhone OS 2.0 | [OldChat2-0.5.1-armv6-beta.ipa](https://github.com/ADkatel/oldchat-ios2/releases/download/v0.5.1-beta/OldChat2-0.5.1-armv6-beta.ipa) |
| ARMv7 | iPhone 3GS, iPhone 4, iPad 1 | iPhone OS 3.0 | [OldChat2-0.5.1-armv7-beta.ipa](https://github.com/ADkatel/oldchat-ios2/releases/download/v0.5.1-beta/OldChat2-0.5.1-armv7-beta.ipa) |

Checksums:

- ARMv6 SHA256 `c54c5921e30f6a99089dcdfb6080a2a8018756bc5521068fe6952e38ddfb892f`
- ARMv7 SHA256 `a963b77f5d46dc38c44c7e21acc86bced4fd2c58d4e89ed14c3b9d0dfdb5d5ac`
- Or download [SHA256SUMS.txt](https://github.com/ADkatel/oldchat-ios2/releases/download/v0.5.1-beta/SHA256SUMS.txt).

Use the ARMv7 package for both supported phones and iPad. The iPad layout uses a sidebar in landscape and a single pane in portrait.

Only the **ARMv6 + iPhone OS 2** combination uses appinstall-ios2; other combinations use their device-appropriate installation method.

## Verification status

- Both 0.5.1 packages passed build, deployment-target, package-structure and local application-identity checks. Host tests cover history storage and migration, Moments, uploads, offline outbox and Lua runtime limits.
- iPhone OS 3.0 is the ARMv7 deployment target. On-device installation, network and UI regression checks remain the user's responsibility.
- This is still a beta build; see the corresponding GitHub Release for details.

## Features

- Native UIKit 2 interface, with no SwiftUI or WebView; portrait phone layout and adaptive iPad panes.
- Login and keychain-backed session; messages, groups, contacts, friend requests, Moments and the Discover page.
- Text, quotes, recalls, system messages, images, static stickers, files, voice messages and limited mini-program cards.
- Local SQLite history cache, paging, foreground synchronisation, incremental watermarks and request deduplication.
- Themes, settings, cache management and chat export.

Beta feature coverage changes between commits. Some entries are display-only; refer to the source and later commits for current coverage.

## Installation

Both IPAs use a local test signature (`application-identifier=local.adkatel.oldchat2`):

- **ARMv6 + iPhone OS 2:** use [appinstall-ios2](https://github.com/ADkatel/appinstall-ios2) for ad-hoc signing and installation.
- **Other combinations, including ARMv7:** use the jailbreak-compatible signing/installation method available for the device and OS. This repository does not include an ARMv7 installer.

Back up application data before installing. The client connects to the OldChat service using a fixed server address and Noise public key; if the OldChat service changes, the source must be updated and the client rebuilt.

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
bash build.sh armv7    # ARMv7, minimum iPhone OS 3.0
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

## iOS 12 version (reference)

A separate UIKit branch provides OldChat for iOS 12 on newer legacy devices:

- [OldChat for iOS 12 (UIKit, ios12 branch)](https://github.com/ningweb1145/oldchat-ios/tree/ios12)
- [Project releases](https://github.com/ningweb1145/oldchat-ios/releases)

This branch was consulted only for a small number of implementation ideas. Protocol and API references for this project come from the public documentation of the [official OldChat website](https://oc.mcl0.cn/) and OldChat community materials.

## Contribution and thanks

The primary contribution to this project comes from the **OldChat community** and the **[official OldChat website](https://oc.mcl0.cn/)**. The OldChat service, protocol, public API documentation and long-term community usage and feedback underpin this client. Thanks to the OldChat community and to the developers, maintainers and participants of the official website.

This is an unofficial port and does not represent the OldChat website or community. Other public clients or branches were consulted only for minor implementation ideas.

## License

- This project is released under the MIT License; see [LICENSE](LICENSE). Original copyright notices and third-party licenses are retained.
- Third-party licenses: `vendor/LICENCE.md`, `vendor/LICENSE` and `vendor/lua54/`
- API documentation: <https://oc.mcl0.cn/api-docs>

iOS 2 port and maintenance: ADkatel. Portions of the code and documentation were produced with AI assistance.

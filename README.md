# 旧聊 iOS2 客户端（测试版）

[English](README.en.md)

> **测试版（Beta）**  
> 本项目仍在开发与实机验证阶段，功能、协议兼容性和稳定性均可能变化。升级前请备份设备数据，并避免把本客户端作为重要账号的唯一使用入口。

旧聊的 iPhone OS 2 原生客户端移植，基于 [ningweb1145/oldchat-ios](https://github.com/ningweb1145/oldchat-ios) 的协议与实现，使用 UIKit 2 编写，面向 ARMv6 与 ARMv7 设备。

## 下载

当前版本：`0.4.107-beta`。两个包均为未签名 IPA，需要越狱设备及对应的签名/安装方式。

| 架构 | 适用设备 | 最低系统 | 安装包 |
|---|---|---|---|
| ARMv6 | iPhone 2G、iPhone 3G、iPod touch 1G、iPod touch 2G | iPhone OS 2.0 | [OldChat2-0.4.107-armv6-beta.ipa](https://github.com/ADkatel/oldchat-ios2/releases/download/v0.4.107-beta/OldChat2-0.4.107-armv6-beta.ipa) |
| ARMv7 | iPhone 4（iPhone3,1/3,2/3,3）、iPad 1（iPad1,1，兼容模式） | iOS 3.2.1 | [OldChat2-0.4.107-armv7-beta.ipa](https://github.com/ADkatel/oldchat-ios2/releases/download/v0.4.107-beta/OldChat2-0.4.107-armv7-beta.ipa) |

校验：

- ARMv6 SHA256：`84786618c85b80f913caf23bba3ca997a13b09b7aed93af67c8ecaec8cabb232`
- ARMv7 SHA256：`745c7edef137afe58929d20ee22f258f36146411db27b777c5f3280a9cfa859e`
- 也可以从 [SHA256SUMS.txt](https://github.com/ADkatel/oldchat-ios2/releases/download/v0.4.107-beta/SHA256SUMS.txt) 下载校验清单。

ARMv7 包最低要求 iOS 3.2.1，不适用于 iOS 3.0–3.2.0。其他设备与固件尚未验证。

## 当前验证状态

- `0.4.107` 的 ARMv6 与 ARMv7 包均已通过构建与包结构检查。
- ARMv6 的 `0.4.107` 仅完成离线检查，尚未完成真机启动确认。
- ARMv7 的 `0.4.107` 已在 iPhone 4（iOS 4.3）与 iPad 1（iOS 3.2.1）上完成覆盖安装和版本回读；新版启动与性能仍需继续验证。
- 上一版 `0.4.106` 曾在这两台 ARMv7 设备上确认可正常启动。

## 功能范围

- UIKit 2 原生界面，不使用 SwiftUI 或 WebView；固定 320 × 480 竖屏布局。
- 登录与钥匙串会话；消息、群聊、联系人、好友申请、朋友圈与发现页。
- 文本、引用、撤回、系统消息、图片、静态表情、文件、语音和部分小程序卡片的展示与受限交互。
- 本地 SQLite 历史缓存、分页与前台同步；服务器请求带增量水位与去重。
- 主题、设置、缓存管理与聊天记录导出等辅助功能。

测试版的功能覆盖会随提交变化。部分入口仅提供展示，当前未完成或非目标范围的功能以源码和后续提交为准。

## 安装

这两个 IPA 是未签名包：

- **ARMv6 设备**：可使用 [appinstall-ios2](https://github.com/ADkatel/appinstall-ios2) 完成 ad-hoc 签名与安装。
- **ARMv7 设备**：需要使用对应设备可用的越狱安装方式自行处理签名/安装；本仓库不包含 ARMv7 安装器。

安装前建议先备份设备上的应用数据。首次运行会连接旧聊服务；客户端中的服务端地址与 Noise 公钥为固定配置，上游服务端变更后需要更新源码并重新构建。

## 构建

构建环境为 Linux（项目在 Debian 上验证），需要：

- Clang 19；
- cctools / `arm-apple-darwin9` 工具链；
- iPhoneOS 2.0 SDK 与 iPhoneOS 4.3 SDK；
- Python 3；
- 可用的 C 标准库与 cctools 头文件环境。

SDK 与工具链不包含在本仓库中。`build.sh` 默认从 `~/ios2` 查找工具链与 SDK，也可以通过 `OC_TOOLCHAIN_ROOT` 指定根目录。

```text
bash build.sh ios2     # ARMv6，最低 iPhone OS 2.0
bash build.sh armv7    # ARMv7，最低 iOS 3.2.1
bash build.sh all      # 依次构建两个包
```

输出文件为 `OldChat2.ipa`（ARMv6）和 `OldChat2-armv7.ipa`（ARMv7）。设置 `OC_CHECKS=1` 时会额外编译测试程序。打包后可用 `verify_package.py` 检查架构、部署目标、包结构与签名分配空间。

## 仓库结构

```text
main.m                   主界面与业务逻辑
*.inc                    功能模块（消息、联系人、设置、朋友圈、主题等）
Wire.m /.h               Noise 加密传输
HistoryStore.m /.h       SQLite 历史缓存与分页
MiniNotes/               Lua 小程序运行环境与打包脚本
vendor/                  Monocypher、cJSON、Lua 5.4 等依赖及许可证
Cards/                   界面图像资源
build.sh                 构建脚本
verify_package.py        IPA 结构与架构校验
```

## 已知限制

- 仍为测试版，部分功能、异常路径与设备组合未完成验证。
- 普通 iPhone OS 2 应用没有现代后台任务；本客户端以前台同步为主，按 Home 结束进程后不会持续接收消息。
- 服务端地址与公钥固定在源码中，服务端迁移时客户端会失联，需要更新代码。
- ARMv6 与 ARMv7 分别面向不同的系统与设备范围；本仓库不提供通用 ARMv7 安装器。
- 部分现代表情、媒体范围和协议扩展只提供静态或受限展示。
- 升级前请保留可回退的旧版本与设备数据备份。

## iOS 12 版本

如果需要在较新的旧设备上使用旧聊，上游提供了适配 iOS 12 的 UIKit 版本：

- [旧聊 iOS 12 版（UIKit，ios12 分支）](https://github.com/ningweb1145/oldchat-ios/tree/ios12)
- [上游仓库与 Releases](https://github.com/ningweb1145/oldchat-ios/releases)

iOS 12 版本由上游维护；本项目面向 iPhone OS 2，二者共用同一套协议与服务。

## 支持与感谢

感谢 [ningweb1145](https://github.com/ningweb1145) 及上游项目的贡献者。旧聊的协议、接口与部分实现来自 `oldchat-ios`；没有上游的开源工作，本项目无法完成 iPhone OS 2 移植。

本项目是非官方移植，兼容性、构建工具和测试以本仓库的实际状态为准。若使用 iOS 12 设备，建议直接使用上游的 `ios12` 分支，并支持上游项目。

## 致谢与许可

- 上游项目：[ningweb1145/oldchat-ios](https://github.com/ningweb1145/oldchat-ios)（MIT）
- 接口文档：<https://oc.mcl0.cn/api-docs>
- 第三方依赖及许可证见 `vendor/LICENCE.md`、`vendor/LICENSE` 和 `vendor/lua54/`
- 本项目采用 MIT License，见 [LICENSE](LICENSE)。上游版权归 ningweb1145 所有。

iOS 2 移植与维护：ADkatel。部分代码与文档由 AI 工具协助完成。

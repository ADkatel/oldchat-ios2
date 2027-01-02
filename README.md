# 旧聊 1.0 · iPhone OS 2 起

[English](README.en.md) · [下载 1.0](https://github.com/ADkatel/oldchat-ios2/releases/tag/v1.0.0) · [反馈问题](https://github.com/ADkatel/oldchat-ios2/issues)

在旧款 iPhone 上读群消息，在 iPhone 4 上发照片，在第一代 iPad 上一边翻会话、一边看朋友圈。旧聊是一款用 Objective-C 和同期 UIKit 编写的**非官方社区客户端**，连接[旧聊](https://oc.mcl0.cn/)服务，支持简体中文和英文。

## 选择安装包

| 设备示例 | 最低系统 | 下载 |
|---|---|---|
| 初代 iPhone、iPhone 3G、iPod touch 1 / 2 | iPhone OS 2.0 | [1.0-armv6 IPA](https://github.com/ADkatel/oldchat-ios2/releases/download/v1.0.0/OldChat2-1.0-armv6.ipa) |
| iPhone 3GS、iPhone 4、第一代 iPad | iPhone OS 3.0 | [1.0-armv7 IPA](https://github.com/ADkatel/oldchat-ios2/releases/download/v1.0.0/OldChat2-1.0-armv7.ipa) |

[SHA-256 校验清单](https://github.com/ADkatel/oldchat-ios2/releases/download/v1.0.0/SHA256SUMS.txt) · [全部版本](https://github.com/ADkatel/oldchat-ios2/releases)

在「我的 → 设置 → 通用 → 关于旧聊」可看到 `1.0-armv6` 或 `1.0-armv7`。安装器若只显示数字构建号，`1.0.6` 对应 ARMv6，`1.0.7` 对应 ARMv7。两者均为 1.0 正式版。

两份 IPA 均使用本地签名，需要支持这类签名的越狱安装环境。**3GS 和 iPad 选 ARMv7**。表中为构建下限，各机型仍需运行自身支持的系统版本。升级前请备份应用数据，保留原应用并覆盖安装。应用标识沿用 `local.adkatel.oldchat2`。

- ARMv6 设备运行 iPhone OS 2 时，请参阅 [appinstall-ios2 安装说明](https://github.com/ADkatel/appinstall-ios2)。
- 其他组合请使用与设备系统兼容的安装工具。仓库不附 SDK 或通用安装器。
- 首次登录需要联网。进入「我的 → 设置 → 语言」可以切换中英文。

## 实机界面

| 消息 | 通讯录 | 我的 |
|:---:|:---:|:---:|
| ![iPhone 4 消息列表](screenshots/iphone-messages.png) | ![iPhone 4 通讯录](screenshots/iphone-contacts.png) | ![iPhone 4 个人页](screenshots/iphone-profile.png) |

![iPad 横屏分栏，左侧会话列表，右侧群聊与引用回复](screenshots/ipad-chat.png)

截图来自 iPhone 4 和第一代 iPad。姓名、账号、消息等私人文字已用 X 替换，头像保留。不同系统的控件和可用功能会有差异。

## 聊天与查找

- **私聊和群聊**　会话列表显示未读数量、在线状态、置顶和免打扰。点标题打开资料，点头像查看对方主页。长按消息可以引用、转发或多选，自己的消息在服务允许时可以撤回。点引用摘要可定位原消息。
- **图片、语音和文件**　点输入栏的加号选择相册、收藏表情、视频或文件。有麦克风时，清空输入框后按住麦克风录音，松开发送。上滑后松开取消，松手前滑回可继续录制。语音播放和视频格式受系统能力限制。
- **翻看历史**　打开会话先读本机已有内容，再同步新消息。向上加载更早记录时优先复用连续缓存，遇到缺口再补取。离线也能看已保存的消息，未发出的文字有感叹号，联网后可手动重发。
- **找回内容**　在资料页打开「查找聊天记录」，可以按关键词、群成员、日期、图片与视频、链接、小程序或名片缩小范围。文件有独立的会话文件和群文件入口，支持筛选、排序、上传和下载。

## 通讯录与群聊

在联系人和群聊之间切换，用搜索栏或字母索引找人。长按联系人可查看主页、发消息或修改备注。申请页集中处理好友申请、群邀请和入群申请，开启自动接受群邀请后隐藏对应栏目。

从群资料查看公告、群号和成员，修改本群昵称，或邀请好友。群主和管理员按权限管理成员、设置禁言和入群审核。点成员可查看资料或调出可用的管理操作。用户和群资料支持分享名片及举报。

## 发现

![iPad 上的发现菜单与朋友圈](screenshots/ipad-moments.png)

- **朋友圈**　每条动态可配最多 9 张图片并设置可见范围。打开详情看大图、点赞、评论和回复，从「动态」回到发生互动的帖子。
- **表情与主题**　在表情包广场预览、收藏和投稿，或批量加入相册图片。主题装扮按「我的」和「商店」管理，效果取决于主题资源与客户端支持的项目。
- **小程序**　搜索商店、下载兼容的小程序，或导入本地 `.cip` 包。长按已安装项目可以管理或导出。内置 Lua 运行环境只提供部分宿主接口，依赖其他平台能力的程序可能无法启动。
- **社区**　在群发现查找群聊，通过公开法庭查看公示内容。开放平台和审核工作台的可用操作由账号权限决定。

## 我的与设置

点个人资料可修改昵称、签名、头像和背景。在「我的举报」中可查看处理进度。旧币页提供余额、明细、签到、刮刮乐和称号管理，聊天中可收发红包、查看领取记录。具体可用性以服务器返回为准。

| 路径 | 可以做什么 |
|---|---|
| 设置 → 账号与安全、多账号管理 | 管理黑名单、自动接受群邀请，切换已保存的账号 |
| 设置 → 消息通知 | 分别控制总开关、私聊与群聊提醒 |
| 设置 → 通用 | 关闭动画，在 iPad 选择竖屏时是否保留侧栏 |
| 通用 → 管理存储空间 | 分开管理聊天记录和媒体缓存，按图片、语音、文件选择保留 7 天、30 天或永不自动清理 |
| 通用 → 导出聊天记录 | 按会话或一次导出本机已缓存的文字记录为 TXT，未同步的历史和附件原件不在导出范围 |
| 通用 → 关于旧聊 | 手动检查正式版本、导出诊断日志。提交反馈前请检查日志是否包含私人信息 |

## 兼容性与已知限制

手机采用竖屏布局。iPad 横屏显示双栏，竖屏可选单栏或双栏。客户端根据设备调整历史读取量、缩略图和内存预算。老系统依赖前台同步，离开应用后无法保证持续收信。部分新表情会转为文本，旧系统也可能无法连接 GitHub 检查更新。

服务地址和公钥固定在客户端内，服务迁移时可能需要升级。极端情况下，超过 200 个会话具有完全相同的毫秒时间戳，服务器分页可能无法继续。客户端会保留同步位置，稍后重试。请勿将本地缓存当作完整备份。

## 从源码构建

在 Debian 上准备 Clang 19、cctools 的 `arm-apple-darwin9` 工具、Python 3、zip，以及 iPhoneOS 2.0 和 4.3 SDK。默认在 `~/ios2` 下寻找 `tools/bin`、`iPhoneOS2.0.sdk` 和 `iPhoneOS4.3.sdk`。

```sh
export OC_TOOLCHAIN_ROOT="$HOME/ios2"
bash build.sh all
python3 verify_package.py ios2 OldChat2.ipa
python3 verify_package.py armv7 OldChat2-armv7.ipa
```

也可单独运行 `bash build.sh ios2` 或 `bash build.sh armv7`。脚本生成预留签名空间的构建产物，安装前还需签名。主机回归入口为 [host_checks.sh](host_checks.sh)，覆盖消息存储迁移、分页、离线待发、媒体复用、版本检查和 Lua 运行时。

## 项目与许可

感谢[旧聊官网](https://oc.mcl0.cn/)、[接口文档](https://oc.mcl0.cn/api-docs)维护者和参与实机反馈的社区成员。较新设备可参考[旧聊 iOS 12 分支](https://github.com/ningweb1145/oldchat-ios/tree/ios12)。本移植由 ADkatel 维护，部分代码和文档由 AI 工具辅助完成。

[MIT 许可证](LICENSE) · [Monocypher](vendor/LICENCE.md) · [cJSON](vendor/LICENSE) · [Lua 5.4](vendor/lua54/)

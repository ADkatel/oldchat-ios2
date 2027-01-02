# OldChat 1.0 for iPhone OS 2 and later

[简体中文](README.md) · [Download 1.0](https://github.com/ADkatel/oldchat-ios2/releases/tag/v1.0.0) · [Report an issue](https://github.com/ADkatel/oldchat-ios2/issues)

Read a group conversation on an early iPhone, share a photo from an iPhone 4, or browse Moments beside your conversation list on a first-generation iPad. This **unofficial community client** connects to [OldChat](https://oc.mcl0.cn/) using Objective-C and the UIKit controls shipped with these devices. The interface is available in English and Simplified Chinese.

## Choose your download

| Example devices | Minimum OS | Package |
|---|---|---|
| Original iPhone, iPhone 3G, iPod touch 1st and 2nd generation | iPhone OS 2.0 | [1.0-armv6 IPA](https://github.com/ADkatel/oldchat-ios2/releases/download/v1.0.0/OldChat2-1.0-armv6.ipa) |
| iPhone 3GS, iPhone 4, first-generation iPad | iPhone OS 3.0 | [1.0-armv7 IPA](https://github.com/ADkatel/oldchat-ios2/releases/download/v1.0.0/OldChat2-1.0-armv7.ipa) |

[SHA-256 checksums](https://github.com/ADkatel/oldchat-ios2/releases/download/v1.0.0/SHA256SUMS.txt) · [All releases](https://github.com/ADkatel/oldchat-ios2/releases)

**Me → Settings → General → About OldChat** shows `1.0-armv6` or `1.0-armv7`. Installers that show only the numeric build number report `1.0.6` for ARMv6 and `1.0.7` for ARMv7. Both are OldChat 1.0.

Both IPAs are locally signed and require a jailbroken device with a compatible installation environment. **Choose ARMv7 for the 3GS and iPad.** The table lists deployment targets. Each device still needs a system version it can run. Back up your data before upgrading, then install over the existing app. The bundle identifier remains `local.adkatel.oldchat2`.

- On an ARMv6 device running iPhone OS 2, follow the [appinstall-ios2 guide](https://github.com/ADkatel/appinstall-ios2).
- For other combinations, use an installer compatible with your device and OS. SDKs and a universal installer are not included.
- Sign in online the first time. Switch languages under **Me → Settings → 语言 / Language**.

## On the devices

| Chats | Contacts | Me |
|:---:|:---:|:---:|
| ![Conversation list on iPhone 4](screenshots/iphone-messages.png) | ![Contact index on iPhone 4](screenshots/iphone-contacts.png) | ![Account and settings on iPhone 4](screenshots/iphone-profile.png) |

![Group chat and quoted replies beside the conversation list on iPad](screenshots/ipad-chat.png)

Captured on an iPhone 4 and a first-generation iPad. Xs replace names, account details and private text. Avatars are unchanged. Controls and available features vary by system version.

## Conversations and search

- **Direct and group messages.** The list shows unread counts, presence, pinned chats and muted conversations. Tap a title for details or an avatar for a profile. Hold a message to quote, forward or select several messages. Recall your own messages where the service allows it. Tap a quote to jump to the original.
- **Photos, voice and files.** Tap the plus button for photos, saved stickers, videos and files. With a microphone connected and the text field empty, hold the microphone to record. Release to send, or slide up and release to cancel. Slide back before releasing to continue. Voice playback and video formats depend on the OS.
- **Local history.** Open a conversation to see cached messages while newer items sync. When you browse older history, the client reuses continuous local ranges and requests missing pages. Cached messages remain readable offline. An exclamation mark identifies an unsent text you can retry after reconnecting.
- **Find a message.** Open Search History from chat details. Narrow results by keyword, member, date, photos and videos, links, mini apps or cards. Chat Files and Group Files provide filters, sorting, uploads and downloads.

## Contacts and groups

Switch between contacts and groups, search by name or drag the alphabetical index. Hold a contact to open a profile, start a chat or change a nickname. Requests brings together friend requests, group invitations and membership applications. Enabling automatic acceptance hides the invitations tab.

Group details include announcements, the group ID, members, your group nickname and invitations. Owners and administrators can manage members, mute users and review join requests according to their permissions. Tap a member to see their profile or available actions. You can share and report both user and group profiles.

## Discover

![Discover and Moments side by side on iPad](screenshots/ipad-moments.png)

- **Moments.** Share up to nine pictures with a post and choose who can see it. Open a post to enlarge photos, like, comment or reply. Activity takes you back to the post where someone interacted with you.
- **Stickers and themes.** Preview, save and submit stickers, or add several photos from your library. Manage themes in My Themes and the store. The appearance depends on the resources provided and the controls supported by the client.
- **Mini apps.** Search the store, download compatible apps or import a local `.cip` package. Hold an installed item to manage or export it. The embedded Lua runtime implements a subset of the host APIs. Apps that rely on other platform features may fail to launch.
- **Community.** Find groups to join and browse public cases. Developer and moderation tools depend on account permissions.

## Me and Settings

Tap your profile to change your nickname, status line, avatar or cover. Track reports under My Reports. The coins page includes a balance, transactions, daily check-in, scratch cards and titles. Send or open red packets in chats and review who claimed them. Availability depends on the service.

| Where | What you can do |
|---|---|
| Settings → Account & Security, Multiple Accounts | Manage blocked users, accept group invitations automatically and switch saved accounts |
| Settings → Notifications | Set the main switch and separate preferences for direct and group messages |
| Settings → General | Disable animations or keep the iPad sidebar visible in portrait |
| General → Manage Storage | Clear history and media separately. Keep selected photo, voice and file caches for 7 days, 30 days or indefinitely |
| General → Export Chats | Export cached messages as TXT for one conversation or all chats. The export excludes missing history and original attachments |
| General → About OldChat | Check for stable releases or export diagnostics. Review logs for personal information before sharing |

## Compatibility and limits

Phones use portrait layout. iPad uses two panes in landscape and offers one or two panes in portrait. History batches, thumbnails and memory budgets vary by device. Sync runs primarily in the foreground. Once you leave the app, delivery may pause. Some newer emoji appear as text. Older systems may be unable to connect to GitHub to check for updates.

The client includes a fixed service address and public key. A server migration may require an update. In the unusual case that more than 200 conversations have the same millisecond timestamp, pagination may stall. The client keeps its position and retries later. A local cache is only a partial backup.

## Build from source

On Debian, prepare Clang 19, cctools with the `arm-apple-darwin9` prefix, Python 3, zip and the iPhoneOS 2.0 and 4.3 SDKs. By default the build looks for `tools/bin`, `iPhoneOS2.0.sdk` and `iPhoneOS4.3.sdk` under `~/ios2`.

```sh
export OC_TOOLCHAIN_ROOT="$HOME/ios2"
bash build.sh all
python3 verify_package.py ios2 OldChat2.ipa
python3 verify_package.py armv7 OldChat2-armv7.ipa
```

For one target, run `bash build.sh ios2` or `bash build.sh armv7`. The outputs have space reserved for signing and must be signed before installation. [host_checks.sh](host_checks.sh) exercises history migration, pagination, offline messages, media reuse, version checks and the Lua runtime.

## Credits and licensing

Thanks to the [OldChat team](https://oc.mcl0.cn/), the maintainers of its [API documentation](https://oc.mcl0.cn/api-docs) and the community members who provided device feedback. For newer hardware, see the [iOS 12 branch](https://github.com/ningweb1145/oldchat-ios/tree/ios12). ADkatel maintains this port with AI assistance for parts of the code and documentation.

[MIT license](LICENSE) · [Monocypher](vendor/LICENCE.md) · [cJSON](vendor/LICENSE) · [Lua 5.4](vendor/lua54/)

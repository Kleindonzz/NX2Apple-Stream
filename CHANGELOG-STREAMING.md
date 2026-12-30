# 串流功能修复与变更记录

NX2Apple-Stream 新增串流功能的每次修复、变更都记录在这里，最新在上。上游功能更新见 CHANGELOG.md。

## 2026-12-30

- 内置 Moonlight 配对交换接通（jielun 认领项，基线 dev 9c977e3，集成于 b05dbfc，CHANGELOG 冲突手工合并）：新增 MoonlightPairing.swift，驱动 vendored moonlight-common-c 的 LiNextPairingStep 状态机（salt/PIN 派生、AES challenge、pairing secret 签名全在 C 核心），Swift 侧负责执行其发出的 HTTP/HTTPS 请求（mTLS 客户端身份、按 unverifiedCertPem 钉服务器证书）、客户端身份与已配对主机记录的 Keychain 持久化、LI_PS_* 状态到 kk 五值 PairingOutcome 的映射。LimelightTransport 不再在 serverinfo 后报 pairingUnavailable：未配对走真实配对（PIN 沿用 core 生成展示、120 秒超时换新时取消旧交换以新 PIN 重启、被拒不重试同 PIN），已配对主机先以钉证书 mTLS HTTPS serverinfo 验 PairStatus 跳过配对，配对成功持久化服务器证书后停在 rendererUnavailable（applist/launch 与视频解码未接，不假装串流）。uniqueId 改稳定 16 位十六进制并随身份存 Keychain（旧 UUID 带连字符会被 C 核心拒绝）。新增 StreamingFailure.pairingInProgress 与文案键 ios.ui.streamingFailedPairingInProgress（10 语，中英德法已译、其余英文，xcstrings 已重生成），serverinfo 解析补 appversion/state。补 MoonlightPairingTests（状态映射、交换循环、请求构造、PEM、存储）。GPL-3.0：流程与 Keychain identity 布局参考 moonlight-ios（NXStream PairManager/CryptoManager/KeychainManager），未逐字复制，署名见文件头。Linux 无 Apple 工具链未编译、未真机验证，待 dev CI 编译与真机配对确认（重点：SecKey PKCS#8 导入、Keychain identity 合成、PIN 超时重启时主机是否报 already-in-progress）。
- iOS 串流入口移至顶部（zhou，真机反馈，基线 dev 9c977e3）：串流键在各布局操作行里与游戏设置键重合，改为顶部工具栏、玩家选择器左侧的固定入口（streaming.open / lib.streaming 不变），竖屏底栏、横屏 Cover Flow、网格 dock、空库页的旧入口全部移除，不再重复；菜单呈现时禁用隐藏的行为保留，文案复用既有 Streaming 键。Linux 未 Apple 编译、未真机验证，待 dev 重编真机确认位置。
- 真机 bug 1 修复（dev 6fa3709 基线）：Moonlight 真正接入 frontend-ios 构建——StreamingCore 默认 transport 改 LimelightTransport（此前 Unavailable 占位，页面落 coreUnavailable），isAvailable=true 先做真实 serverinfo 拉取、配对步仍诚实报 pairingUnavailable；project-shell.yml 的 DmShell/DmShellTV 显式依赖 MoonlightCore product，不只靠 ShellUI 传递链接。Linux 未 Apple 编译、未真机验证，待 dev CI 与真机确认。
- 真机 bug 2/3 修复（dev 6fa3709 基线）：Apple TV 列表改 devicectl --json-output 解析，只收 tvOS 平台（此前纯文本过滤把 iPhone 也混入、整行当设备名致乱码），设备名用 deviceProperties.name；选中设备 id 传入 buildInstallAppleTV(selectedDeviceID:)，不再选了不生效。补 SunshineAppleTVTests。Linux 未 Apple 编译、未真机验证。
- 修复真机串流五项（kk，基于 dev 6fa3709）：运行中的 Sunshine 若在另一份启动台副本里（如 /Applications/NX2Apple22.app），此前按当前包路径判为外部安装、查错 Keychain 槽，自动注册与已配对客户端列表被静默跳过，串流只进 Mac 桌面、设置显示暂无已配对；改为按包内布局识别内置副本。注册改为启动台启动即触发（不等打开设置），保存后回读 /api/apps 核验条目命令，失败清去重键待下次刷新重试；启动命令的直达通知间隔 1 秒发两次，启动台未运行时首次通知不再丢失。已配对列表读不到（无可用凭据或 API 拒绝）明示暂时读不到，不再误报暂无，文案中英德法齐全。串流显示模式改即时生效：关关闭游戏库浮层，选布局且 Sunshine 运行中即呈现，不再只在客户端打开启动台时读一次。Sunshine 权限仍如实未知（其 TCC 授权启动台查不到，不假装已授权）。补 SunshineHostTests 两例回归。Linux 无 Apple 工具链未编译，本地化键测试 15 项通过，Swift 编译与真机复测待 dev CI 与 jianhui Mac 确认。
- 修复真机截图 5 项 UI bug（zhou，patch 回传集成，基线 dev 6fa3709）：Apple TV 构建页设备列表改走 devicectl JSON 结构化解析并按 platform 过滤（tvOS 只列 Apple TV、iOS 只列 iPhone/iPad），不再把含 iPhone 的原始表格行整行当设备名（乱码与混入同源），选中设备按 UDID 绑定「将安装到」提示与构建目标，选中失效报 no-device 不再默认第一台；Mac 设置「Apple TV 版」设备信息改结构化行（设备名 · 型号 · 连接状态），卡片出现时主动刷新设备。iOS 启动台串流入口从右下浮层移入各布局操作行（竖屏底栏、横屏 Cover Flow 操作行、网格 dock、空库页），不再压住底部「开始」大按钮。iOS 串流页步骤行标签单行不换行加缩放、分隔线保最小宽，窄屏不再竖排挤压。全局用户可见文案去掉 NXStream 口径改内置串流（l10n 10 语 5 键、串流页 coreUnavailable 文案、README 中英），代码标识符、配对协议名与历史条目不改；新增 stream.appleTVInstallTarget 与 stream.deviceConnected/deviceDisconnected 10 语齐全，删 stream.appleTVSelectHint，Localizable.xcstrings 已重新生成。补 DeviceTools 平台拆分回归测试。Linux 本地跑 l10n/tools python 测试与目录检查，未跑 swift test、未真机验证，待 dev 分支 CI 与真机复核截图五处。
- 集成合并说明（dev）：jielun 真机 1/2/3、kk host 五项、zhou UI 五项四份 patch 同基线 6fa3709 一并集成。zhou 与 jielun 都改 Apple TV 设备解析，合并保留两边：设备列表走 zhou 的 DeviceTools.pairedDevices 分平台（tvOS/iOS 分列、结构化名称/型号/连接状态）与选中 UDID 绑定安装目标、安装前校验仍配对且平台匹配；保留 jielun 的 parseAppleTVs（platform/deviceType 双识别）与回归测试、未选设备时回退目标列表首台。kk 的 pairedClientsUnavailable 键补齐其余六语言英文占位，十语言键数齐平。未 Apple 编译、未真机验证，待 dev 重编与真机确认。
- dev 分支集成两份 patch（用户新规矩：NX 修改与重编只在 dev/nx2apple-dev-app，main 不动）：jielun shell1142，xcodeBuildFailure 摘要改取最后一行匹配错误（此前取第一行），与 ShellInstallTests testOtherXcodeFailuresStillShowTheLastError 期望对齐，分类不变；zhou sv fail.* 瑞典语补译，fail.compileError/signingError/certificateError 的 what/next 由英文占位译为自然瑞典语。集成时发现 dev 的 l10n 同步遗留：de/en/fr/zh 把 dev.compileFailed/certificateFailed 与 fail.*Error 六键错嵌进 _language 对象、es/it/ja/ko/pt-br/sv 缺这八键，一并按 main 1e00f85 的键位与译文修正（十个语言文件与 main 一致）。本地检查见提交说明，Swift 编译与 tests 待 dev 分支 CI 确认，未真机验证。

## 2026-12-29

- DEV 构建规格改定（用户指令）：不改包名、只改文件名。包内 CFBundleIdentifier 恢复原版 org.nxnative.NSPortBuilder，CFBundleName/CFBundleDisplayName 恢复 NX2Apple，仅 App 文件夹名 NX2Apple DEV.app 与产物 NX2Apple-DEV-macOS-arm64.zip 带 DEV。同 Bundle ID 与原版共用偏好域、不能与原版同时运行，自更新安装目标为同目录 NX2Apple.app，故 DEV 版不要装进 /Applications、不要在 DEV 里点更新或卸载。未编译未真机验证，待本地与线上各跑一份确认。

- 修复构建失败误报「签名失败」（同步 main b18123e）：xcodebuild 在签名步先编译，ShellInstall+Failure.swift 兜底此前一律报 dev.signFailed，编译错误也被说成签名失败。BuildFailureClassifier 新增 xcodeBuildFailure 分类（编译/签名/证书三类，编译优先于签名、证书优先于通用签名），抽取关键错误行作摘要；新增 BuildFailureKind.compileError/signingError/certificateError，失败卡片显示真实类别与错误行，签名/证书类给打开 Xcode 按钮。文案 dev.compileFailed/dev.certificateFailed 与 fail.*Error.what/next 中英德法齐全（其余语言回退英文）。补 BuildFailureRowsTests 回归。Linux 无 Apple 工具链未编译未真机验证，待云端 swift test 与真机构建失败各一例确认。GPL-3.0 影响不变。

- DEV 分支同步 main（防复发核销）：dev/nx2apple-dev-app 此前停在 1b6bbf3 基线，漏同步 main 的 tests #62 UI/i18n、tests #69 条件依赖、CI python3 与 READERS 登记等修复；StreamingFailure 加 Error 与 check_bundle 含空格路径两项在两分支各修一次、内容已一致。本次合并 main f1785c3 进 DEV 分支，仅 CHANGELOG 冲突、保留两边条目，DEV 名称/Bundle ID/产物规格不变。未编译未真机验证，待 DEV 分支重跑构建确认。

- 修复 tests #69 Host/iOS 新失败（jielun）：StreamingFailure 修复已生效，MoonlightCoreTests 的 macOS 测试包链接失败，MoonlightCommonC.o 引用的 OpenSSL/Expat 符号未链入。根因是 vendored libcrypto/libssl/libexpat xcframework 只有 iOS/tvOS 切片、条件依赖也只挂 iOS/tvOS，但 MoonlightCore 对 MoonlightCommonC 是无条件依赖，SwiftPM 把 C 对象链进 macOS 测试包后符号无处解析（Swift 侧 import 与唯一 C 调用本就有 #if os(iOS) || os(tvOS) 守卫，macOS 设计上不调用 C 核心）。修复：MoonlightCore 对 MoonlightCommonC 的依赖改条件 .when(platforms: [.iOS, .tvOS])，与 Swift 守卫和二进制切片对齐；iOS/tvOS 链接不变，macOS 包与测试包不再拉入 C 对象。未链系统 LibreSSL/expat（版本与 ABI 不匹配 vendored OpenSSL 4.1.1）。Linux 无 Apple 工具链未编译、未真机验证，待集成后云端 swift test 确认 MoonlightCoreTests 在 macOS 链接并通过。GPL-3.0 影响不变。

- 修复 tests #68 Host/iOS 编译失败（jielun）：MoonlightHTTP.swift:111 与 :260 的 Result<StreamingServerInfo, StreamingFailure> 要求 Failure 遵循 Error，StreamingFailure 此前只遵循 Equatable、Sendable。给 StreamingFailure 加 Error 遵循（StreamingPhase.swift 一行），全仓 Result<_, StreamingFailure> 仅此两处，构造点与 phase/transport 关联值用法不变。Linux 未 Apple 编译、未真机验证，待集成后云端重跑确认。

- 修复 tests #62（run 52521486930，main 1b6bbf3）两项 UI/i18n 失败（zhou，patch 回传集成）：iOS shell 串流失败文案走 ShellUI 自有 ShellStrings 目录（新增 StreamingFailure.localizedMessage，StreamingView 改用它并补 ShellUITests 回归），不用 Mac 前端 package 内部的 L10n 表，frontend-ios 内无 L10n 引用；补齐 ios.ui.streaming* 未译键（es/it/ja/ko/pt-br/sv 共 17–19 键）与状态词 Streaming/Offline/Online 的 de/fr/es/it 翻译（stream.title、stream.sessionOffline、ios.ui.streamingTitle、ios.ui.streamingOnline），Localizable.xcstrings 由 tools/l10n_shell_catalogs.py 重新生成。LibraryFolderWatcher/LaunchAtLogin/GamepadMapping 三条单失败与本次改动无关（后两名在 1b6bbf3 基线无对应测试，前者为 FSEvents 防抖时序测试），待 CI 日志定性。Linux 本地验证 python 本地化测试与目录生成检查，无 Mac，swift test 与 iOS 编译待云端重跑，未真机验证。

- CI 监控两项修复（tests #62 run 52521486930，main 1b6bbf3）：Patch queue 的 test_app_version.py READERS 白名单补登记 build-mac-app-online.yml（它与 build-mac-app.yml 同样从 frontend/Sources/NXModel/AppUpdateStore.swift 读 appVersion，方式合规，本地 3 例全过）；Tool tests 在 self-hosted macOS runner 上跳过 setup-python 用系统 python3、没有裸 python 别名，Run the test files 步的 heredoc 改 python3、子进程改 sys.executable，修 python: command not found exit 127。Tool tests 未在 self-hosted runner 验证，待集成后 CI 确认。
- 修复 DEV 一次性构建 bundle 检查 64 项误报（kk）：check_bundle.sh 链接检查原用 awk 取 otool -L 每行第一字段，DEV 包名「NX2Apple DEV.app」含空格，bundle 内绝对路径被截断成「NX2Apple」与自身路径对不上，xcodegen 与 Python Crypto/fontTools 的 .so 全被误判外链。改整行解析（去缩进、去尾部 compatibility version 后缀、保留含空格完整路径），APP/RES 先绝对化，bundle 内路径判合法；/opt/homebrew、/usr/local 等真外链仍失败。合成 otool 输出本地验证：DEV 空格自链接、bundle 内链接、系统链接、@rpath 通过，外链三例仍报。同一修复已同步进 main（main 包名无空格但解析同样脆弱）。无 Mac 未云编译验证，待 dev 分支重跑 Build NX2Apple macOS (online) 确认。

- macOS 一次性 DEV 构建（jianhui 指令，分支/PR 不进 main 正式版）：线上打包产物改 NX2Apple DEV.app，CFBundleName/CFBundleDisplayName 为 NX2Apple DEV，Bundle ID 加 .dev 后缀（org.nxnative.NSPortBuilder.dev）与正式版分开，产物 NX2Apple-DEV-macOS-arm64.zip 单独 artifact、不覆盖正式版产物与更新通道；签名前 chmod +x 主可执行文件并 test -x，ad-hoc 签名后 codesign --verify --deep --strict。背景为 NX2Apple.app 在 Mac 上报 -47 无法打开。iOS/tvOS 启动台与 self-hosted 正式打包线不变。未编译未真机验证，待分支 workflow_dispatch 重编后在 Mac 确认能打开。

- 脚本执行位修复与本地编译发布：frontend/tools/bundle_sunshine.sh 与 frontend/tools/check_bundle.sh 的 git mode 由 100644 改为 100755（ae9ddb7，Codespaces 终端 git update-index --chmod=+x 提交），workflow 直接调用不再 permission denied（此前靠打包前 chmod 绕过）。remove 修复（120b919）在 jianhui Mac self-hosted 本地编译验证成功：Build the NX2Apple app (macOS) #51（run 52518369165）。Release v2026.12.29-2028 发布。未真机验证项不变：内置 Sunshine 配对、连接直达游戏库、大屏焦点/手柄、真实串流画面声音（transport 仍占位落 coreUnavailable）。

- 修复真机 iOS 构建 MoonlightCore 编译失败（jielun）：StreamingCore.removeHosts 用的 savedHosts.remove(atOffsets:) 是 SwiftUI 的 RangeReplaceableCollection 扩展，MoonlightCore 只 import Foundation/Network/Combine，Xcode 27.2 报 no exact matches in call to instance method 'remove'。改 IndexSet 降序手动 remove(at:) 删除，不引 SwiftUI，行为不变（多选删除、持久化、选中主机被删清选中并回 idle），补 MoonlightCoreTests 回归测试。全仓复查 remove(atOffsets:)/move(fromOffsets:) 仅此一处，ShellUI 的 onDelete 调用方不受影响。Linux 未编译未真机验证，待集成后 jianhui Mac self-hosted 编译验证。

- 四项队列集成收尾与发布（main `ee0ce74`）：Patch queue 与 Qt front end 已在云端转绿（tests run 52487378985，Patch queue 既有失败修复、Qt i18n 键排序修复均生效）；libexpat 2.11.0 与 OpenSSL Apache-2.0 LICENSE 补齐，Moonlight C 核心启用（Pairing.c 编译、配对入口链接，尚无调用方）；预编译依赖切片不入仓，改构建时由 fetch_moonlight_deps.py 拉取钉 sha256 的 moonlight-apple-deps v4 包组装。self-hosted runner（jianhui-mac）workflow 适配：跳过 setup-python 用系统 python3、pip 改 --user --break-system-packages（Homebrew Python externally-managed）、DEVELOPER_DIR 改用本机 xcode-select 本地 Xcode、打包前 chmod bundle 脚本。新建线上 workflow build-mac-app-online.yml（hosted runner），首跑成功（run 52503346764）。Release v2026.12.29-1903 发布：NX2Apple-macOS-arm64.zip（约 250MB）。GPL-3.0 分发约束不变（公开仓库源码+Release 链接 commit+app 内 LICENSE）。未真机验证：内置 Sunshine 配对、连接直达游戏库、大屏焦点/手柄导航、真实串流画面声音（transport 仍占位落 coreUnavailable，真实配对流程与解码渲染未接）。

- 集成四项修复与核心 v4：Patch queue 既有失败修复（jielun：test_release_manifest 三测试类隔离 GITHUB_REPOSITORY，fork CI 值与硬编码期望不一致致 3 例失败，附 xcstrings 重生成）；Mac launcher 编译修复（kk：SunshineStore.runTool 与 performAppleTVBuildInstall 标 nonisolated，解 main actor 隔离报错）；i18n 键排序修复已在 cbf1500（zhou）；Moonlight 核心 v4（jielun 增量）：OpenSSL 4.1.1 头文件 vendoring、libcrypto/libssl xcframework 四切片条件链接 iOS/tvOS、C 核心启用去 .c 排除与 shim、enet receivedPeerAddress 改名对齐、MoonlightHTTP 接缝（serverinfo/applist/launch 请求构造与 XML 解析），transport 仍诚实报不可用落 coreUnavailable。集成处补齐：libexpat 2.11.0 自同一 moonlight-apple-deps v4 包 vendoring（头文件+xcframework 四切片+MIT LICENSE），src/Pairing.c 启用编译、配对入口 iOS/tvOS 链接（尚无调用方，真实配对流程未接）；预编译 .a 切片约 63MB 不入仓，改由 frontend-ios/tools/fetch_moonlight_deps.py 构建时下载钉 sha256 的 moonlight-apple-deps v4 包组装 Vendor xcframework（build_shell.sh 已接，CI workflow 待加同一步）；OpenSSL Apache-2.0 LICENSE 文本补入 openssl/LICENSE.txt；v4 新增文案键 ios.ui.streamingFailedPairingUnavailable 手工补入 10 语 l10n（中英德法已译其余英文），并把 10 语顶层键整体排序（v3 追加键块未排序，Qt i18n sorted 测试会失败）。GPL-3.0 分发约束不变（公开仓库源码+Release 链接 commit+app 内 LICENSE）。待云编译验证链接，未真机验证。

- 修复 l10n 键嵌套：core v3 新增的 9 个 ios.ui.streaming* 键被误写进 10 语 l10n JSON 的 _language 对象内（顶层查不到、Qt 本地化键测试失败），移回顶层；本地 test_localization_keys.py 10 项全过。macOS 编译 run 52479941672 attempt 2 Build 步仍 exit 1，待新一轮云编译确认。未真机验证。

- Moonlight 核心第 1 项 v3（jielun，取代 v2 不叠加）：新增 StreamingSpec 核心规格契约，按 kk 接口落地默认选固定条目 NX2Apple 直达游戏库、找不到回退应用列表不自动连 Desktop，PIN 客户端生成 4 位、120 秒超时自动换新不复用、被拒换新不重试同 PIN、失败五值枚举，serverinfo 为准更新配对与 codec、TXT 不依赖保留手动 IP，参数 iPhone 1080p60/20Mbps 与 Apple TV 4K60/40Mbps 两档 HEVC 回退 H.264 码率钳制 1–100Mbps；按 zhou 接口核心回报退出二次确认、手动退出与异常断线文案分开、重连进度与 reconnecting 状态、tvOS 构建/签名状态机预留；app 内附 Moonlight LICENSE，GPL 源码提供为公开仓库链接加 Release commit 占位（发布时填实际 commit）。crypto 仍缺、transport 仍占位落 coreUnavailable，未编译未真机验证，待云编译与真机确认。

- Moonlight 核心最小闭环集成（jielun 第 1 项 v2，取代 v1）：frontend-ios 新增 MoonlightCore（主机模型、phase 状态机、Bonjour _nvstream._tcp 发现、保存/配对标记持久化、MoonlightTransport 协议缝）与 MoonlightCommonC（vendored moonlight-common-c GPL-3.0 + enet 1.3.13/nanors MIT，LICENSE 与署名保留）；StreamingView 改 core 驱动、TODO(core) 移除，状态机按 zhou 接口含 reconnecting（断线重连/返回，手动退出与异常断线文案分开）；串流参数按 kk 约定：条目名固定 NX2Apple 默认直达游戏库找不到回退列表不自动连 Desktop，iPhone 默认 1080p60/20Mbps/HEVC 回退 H.264，Apple TV 4K60/40Mbps/HEVC 码率可调，PIN 客户端生成 4 位在 Mac 设置卡输入、被拒不重试同 PIN，TXT 不依赖以 serverinfo 为准保留手动 IP。仍缺 OpenSSL/mbedTLS，vendored .c 继续排除只编 shim，transport 占位连接诚实落 coreUnavailable 不假装串流；OpenSSL 预编译依赖包已备给 jielun。GPL-3.0：C 核心链入共用启动台后整个 app 分发受 GPL-3.0 约束，仓库公开即源码、Release 放链接与 commit、app 内附 Moonlight LICENSE（kk 约定）。未编译未真机验证，待云编译与真机确认。

- 修复 macOS 云编译 Build 步失败（52475211943、52476514813 均 exit 1）：StreamingLibraryView 用了 macOS 14 的双参 onChange，部署目标 macOS 13 编不过，改回单参；StreamingCard 把 SunshinePermissions 结构体与 .unknown 比较，改为三项权限全 unknown 才显示未知态。待云编译确认，未真机验证。

- 修复 tests 的 Qt front end 失败：stream.appleTVStatus.* 与 stream.displayMode.* 是运行时拼出的动态本地化键（StreamingCard/AppleTVBuildView），此前未登记在 frontend/Tests/l10n-key-rules.json 的 dynamicKeys，test_localization_keys.py 把它们判为未使用键而失败（d206831 引入 appleTVStatus 键后开始）。补登记两条 dynamicKeys；另删除无任何源码使用的 stream.waitingInterface 键（10 语同步），它同样会被判未使用键。Patch queue 失败为既有问题（82b2015 及更早已同因失败，与本次串流集成无关），另行处理。

- 串流设置卡接主机接口（zhou，纯 UI）：已配对客户端行实显计数与名单（真实数据）；Sunshine 权限行按未知态显示并给系统设置检查引导，不假装已授权；正在串流的客户端行呈现离线/可用，其余状态预留文案等主机真实报告。接口定义（SunshineStore 的 permissions/pairedClients/sessionState）待 kk 合并，本 patch 只按接口名接 UI。新增文案中/英/德/法齐全。无 Mac 未编译未真机验证，待云编译与真机确认。

- 大屏幕模式 UI 收尾（zhou，纯 UI）：电视模式按 16:9 舞台居中、非 16:9 窗口不拉伸封面；焦点环缩放不再被网格裁切；上下移动按行列走（首行上移不跳格、下移保持列）；游戏库变化时焦点自动收回范围内；底部显示当前焦点游戏名、未就绪提示与位置计数，未就绪封面变暗；手柄热插拔后也能导航，左摇杆阈值触发一推一格；方向键可长按连移、回车/Esc 不连发。iPhone 呈现维持 iOS 样式。新增文案中/英/德/法齐全。无 Mac 未编译未真机验证，待云编译与真机确认。

- iOS/tvOS 串流入口 UI 收尾（zhou，纯 UI 未碰 Moonlight 核心）：串流页呈现完整界面状态机（发现中/已发现/未发现、已保存主机在线状态与删除、手动添加地址校验、配对 PIN 占位与等待、连接中、直达游戏库、失败重试），四步进度（发现/配对/连接/游戏库）随状态点亮，记住上次主机；Moonlight 核心未接入时连接明确落入核心未接入状态并引导 NXStream，不假装串流，真实 PIN 与连接状态等核心接口（代码内 TODO(core) 标注）。页面与游戏库入口文案全部本地化（ios.ui.streaming* 25 键，中/英/德/法及其余 shell 语言齐全，catalog 由工具生成）。无 Mac 未编译未真机验证，待云编译与真机确认。

- 主机核心复核补缺口（kk）：修复自动注册 NX2Apple 应用不生效——POST /api/apps 缺 index（新应用须 -1、更新须当前 index）被 Sunshine 拒绝，客户端只看到 Desktop/Steam；注册触发从仅启动/卡片配对后扩到刷新发现 Sunshine 运行中即注册，旧命令路径自动更新，保存失败重试不再静默。内置 Sunshine 改用独立 HOME（~/Library/Application Support/NX2Apple/SunshineHome）运行与设凭据，不再与外部安装共享 ~/.config/sunshine，托管凭据接管不再覆盖用户外部账号与应用列表；运行中进程按路径区分内置/外部。PIN 配对按响应体 status 判定成败（错误 PIN 也是 HTTP 200），支持 pairing_id 待配对列表，托管密码失效时自动重新生成重试一次；Keychain 托管/外部凭据分槽存储互不覆盖，旧单槽自动迁移。打包：nxbuild.py fetch 先打包 Sunshine 再查 nxkit pin，check_bundle.sh 缺 Sunshine.app 改为失败。新增 UI 真实状态接口：SunshineStore 的 permissions（Sunshine 自身 TCC 权限启动台查不到，如实 unknown）、pairedClients（/api/clients/list）、sessionState（无会话 API，仅 offline/available）。无 Mac 真机验证，待云编译与真机确认。

- tvOS 构建页 UI 收尾（zhou，纯 UI 未碰主机/Moonlight 核心）：构建页呈现状态机（待机/构建中/已构建待签名/失败，安装中与成功态预留给签名安装接口），四步进度（找设备/构建/签名/安装）逐项标完成/进行中/等待/失败，构建中带进度条；构建前检查行明示配对状态，开发者模式与签名状态暂无接口如实标注未核对；失败明示原因（构建失败附可选中复制的编译输出）并给重试入口；已配对设备可点选，设备列表接口接通前明示仍装第一台。新增文案中/英/德/法齐全。无 Mac 未编译未真机验证，待云编译与真机确认。

- 串流设置卡 UI 收尾（zhou，纯 UI 未碰主机/Moonlight 核心）：PIN 输入只留数字、粘贴自动清洗、输满 4 位自动配对、配对码被拒后清空重试；配对结果行加状态点与图标区分成功/失败/进行中；显示模式改启动台分段控件并明示自动目前按电视大屏呈现；Apple TV 区收敛为构建页入口，构建目标选择与刷新移到构建页；已配对客户端、Sunshine 权限、正在串流的客户端三行占位等主机接口。新增文案中/英/德/法齐全。无 Mac 未编译未真机验证，待云编译与真机确认。

- Apple TV 方向纠正：Apple TV 不传输游戏数据、不构建游戏；macOS 启动台新增专门的 tvOS 启动台构建页（串流卡片进入），构建并签名安装含 Moonlight 的 tvOS 启动台到 Apple TV，游戏与数据留在 Mac、电视只串流游戏库。iOS 维持官方每次构建签名安装启动台+传数据链路，Moonlight 随每次构建编入。

- 官方链路确认与修正方向：官方每次构建游戏走 Route C 共用启动台链路（frontend/Sources/NXCore/ShellInstall.swift）：build_shell.sh 生成 DmShell 工程并链接 frontend-ios 的 ShellUI/ShellControllers/ShellHost，xcodebuild 用 Apple 账号团队签名，devicectl 覆盖安装（保留 Documents），再传输游戏数据。Moonlight 串流页在 ShellUI 内，因此每次构建签名重装启动台都会一起编进去，不会被覆盖；macOS 侧卡片的 iOS/tvOS 构建入口只是配合状态/检测，不替代官方链路。project-shell.yml 增加 _nvstream._tcp Bonjour 声明与 DmShellTV tvOS target（同一 ShellUI 包扩展，游戏 framework 为 iOS 构建不进 tvOS，tvOS 先串流页直达 Mac 游戏库）。

- 共用 app 架构确认：原版 iOS 构建有共用 DmShell 容器 app（另有独立游戏 app 模式）；Moonlight 串流页位于 ShellUI、随共用启动台 app 一起构建安装，更新共用 app 即更新串流、容器游戏数据保留，不做每游戏一份。Apple TV 同理。GPL-3.0 影响已注明 README（中英）与本记录：内置 Moonlight 后整个 iOS/tvOS 共用启动台 app 分发受 GPL-3.0 约束。

- 大屏幕模式第一版：启动台新增串流呈现（设置 → 串流可选自动/电视大屏/iOS 样式/关闭并记住；串流连接打开启动台时自动启用）。电视模式 16:9 大封面大字体焦点高亮，iOS 样式按原版 iOS 启动台横屏方图标网格；方向键/回车/Esc 与直连 Mac 的手柄方向键/A/B 导航选游戏，复用游戏库数据与启动逻辑。未做：按客户端类型自动区分电视/iPhone（主机侧暂不可见，自动=电视模式）、手柄回传导航待真机验证。
- iOS 原版启动台加串流第一版：frontend-ios 游戏库新增「串流」入口与页面，Bonjour 发现 _nvstream._tcp 主机、可手动添加并记住地址。Moonlight 协议核心（Limelight/moonlight-common，GPL-3.0）尚未接入，配对/解码渲染未完成，页面内明示；引入后整个 iOS app 分发需遵循 GPL-3.0。现阶段连接走 NXStream（自动进入 Mac 启动台游戏库）。
- iOS 版同样支持在 macOS 启动台构建：串流卡片客户端构建区 iOS/Apple TV 并列可选，同一流程（devicectl 发现设备、按目标 triple 构建 ShellUI、签名/安装状态明示）。
- Apple TV 版以原版启动台为基础：frontend-ios Package 增加 tvOS 26 平台，复用 ShellUI 游戏库与串流页面（Moonlight 核心接入程度同 iOS，第一版未接通协议）；macOS 启动台串流卡片新增 Apple TV 区：devicectl 发现已配对 Apple TV、构建 tvOS 代码、状态与前置条件（配对/开发者模式/签名）明示。签名打包安装尚未接通，如实标注。
- Apple TV：ShellUI 仅 iOS/macOS 平台且深度依赖 UIKit 导航/焦点系统，移植 tvOS 成本高；tvOS 以 NXStream tvOS target 为基础，连接后自动启动 NX2Apple 应用进入启动台大屏幕游戏库（遥控器/手柄焦点导航在启动台大屏幕模式内），与电视模式一致。

- 真机验证（jianhui 截图）：NXStream 已装 iPhone 并与 Mac 上 Sunshine 配对成功，应用列表显示 Desktop/Steam；画面、声音、延迟待确认。
- 连接直达游戏库：NX2Apple 应用命令在打开启动台后发分布式通知，启动台切到游戏库页并全屏前置，手机串流画面即游戏库。
- 启动台注册为 Sunshine 应用：启动串流主机/配对成功后经 Sunshine API（/api/apps，托管或已存凭据）幂等注册「NX2Apple」条目，命令为 open -a 启动台本身，客户端应用列表可直达启动台；游戏逐个注册留作后续。

- 完全内置串流（jianhui 要求）：Sunshine 打包进 app（新增 frontend/tools/bundle_sunshine.sh，构建时下载官方 Sunshine v2026.914.233613 macOS arm64 dmg、校验 sha256、提取 Sunshine.app 到 Contents/Resources 并附 GPL-3.0 LICENSE，保留 Sunshine 官方签名；由每次组装必跑的 nxbuild.py fetch 调用，避开 bundle_tools 缓存跳过；check_bundle.sh 增加 Sunshine 校验）。配对码内置到设置：串流卡片新增 4 位 PIN 输入+配对按钮，POST https://127.0.0.1:47990/api/pin（Basic auth、自签名证书仅放行 loopback）；内置 Sunshine 由启动台自动托管凭据（Keychain 存储、首次配对停→sunshine --creds 设随机密码→重启），外部 Sunshine 用卡片填写的网页账号（存 Keychain，不覆盖用户账号）；配对结果在卡片内显示。新增 13 个 stream.* 本地化键（中英德法已译，其余英文）。
- 同步上游 LNPANDY/NX2Apple：e32fd69..09957295b（v1.5.8，4 个提交，2026-12-28），23 个文件，无串流文件冲突（4cf30f9）。

- 发布 Release [v2026.12.29-1346](https://github.com/Kleindonzz/NX2Apple-Stream/releases/tag/v2026.12.29-1346)：附件 NX2Apple-macOS-arm64.zip（189 MB，ad-hoc 签名），取自「Build the NX2Apple app (macOS)」#6（main 13fdf37）artifact；串流真机验证待进行。新增手动 workflow `publish-mac-release.yml`，从指定 build run 的 artifact 取 app zip 建 Release（浏览器无法解 artifact 内层 zip，改走 runner 发布）。
- 修復 Streaming Tests 全量測試 26 個失敗：23 個 stream.* 串流字串補德文、法文翻譯（stream.status 為 Sunshine 專名，加入德/法未翻譯允許清單）；新 View StreamingCard 納入 gallery coverage（settings scene），COVERAGE.md 更新為 246 of 256。
- 合并 Dependabot PR #1：内置 Python 依赖 pycryptodome 4.7.0 → 4.8.0（仅 requirements.txt 版本与哈希）。

- 独立建仓：从 fork 导入为独立公开仓库 Kleindonzz/NX2Apple-Stream，保留完整历史。
- README（英文/中文）新增「局域网串流」章节。
- 云编译验证：frontend `swift build` 与 SunshineHostTests 在 GitHub Actions（xcode-27 runner）通过。

## 2026-12-28

- 修复 StreamingCard.swift 编译错误：`store.state.path.map(RepoLayout.shortPath)` 类型不匹配（shortPath 带默认参数，不能直接作单参闭包），改为 `map { RepoLayout.shortPath($0) }`（3ea47cb）。
- 串流阶段 2：启动台内置 Sunshine 主机管理——设置 → 常规新增串流卡片，检测 Sunshine 安装位置、启停主机、打开配对页、显示局域网 IP，未安装时给出安装与权限引导；新增 SunshineHost / SunshineStore 与单元测试，23 个 stream.* 本地化键（中英已译，其余暂用英文）。Sunshine 不打包进仓库、不改动其代码。
- fork 的 GitHub Actions 此前从未触发，新增轻量 frontend 编译 workflow（swift build + SunshineHostTests）做云端验证。

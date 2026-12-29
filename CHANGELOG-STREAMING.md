# 串流功能修复与变更记录

NX2Apple-Stream 新增串流功能的每次修复、变更都记录在这里，最新在上。上游功能更新见 CHANGELOG.md。

## 2026-12-29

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

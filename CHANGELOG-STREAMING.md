# 串流功能修复与变更记录

NX2Apple-Stream 新增串流功能的每次修复、变更都记录在这里，最新在上。上游功能更新见 CHANGELOG.md。

## 2026-12-29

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

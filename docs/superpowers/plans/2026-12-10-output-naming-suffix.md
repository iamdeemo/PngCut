# PngCut macOS 命名后缀实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 macOS 设置中自定义目前写死的 `_pngcut`。

**Architecture:** 用一个可校验的 `OutputNamingSuffix` 值表示已保存的后缀，由 `AppModel` 持久化并在规划输出时传给 `OutputPlanner`。设置视图保留输入草稿并显示预览和错误；队列继续使用已确定的路径。

**Tech Stack:** Swift 5.9、SwiftUI、Foundation、XCTest。

**Spec:** `docs/superpowers/specs/2026-12-10-output-naming-suffix-design.md`

## Global Constraints

只改 macOS；旧设置和默认命名兼容；普通覆盖模式与生成 GIF 文件名沿用现有规则。

## Review Focus

空后缀不会覆盖文件或复用源目录；同批任务可以使用同一外层输出目录；坏的存储值会回退默认值而空值会被保留；已在队列的任务不改名；能容纳后缀的长文件名不会仅因临时文件名而失败。

### 输出规则和设置

- [x] 先在 `macos/PngCutTests/OutputPolicyTests.swift` 测试自定义及空后缀、重名、目录结构、GIF 与覆盖边界，在 `PngCutTests.swift` 测试设置保存和任务路径。
- [x] 在 `macos/PngCut/Domain/OutputPolicy.swift` 定义 `OutputNamingSuffix.init(_:) throws`，通过 `OutputPlanner` 应用后缀并保留路径预留。临时文件继续放在目标目录中，使用短的固定前缀和唯一标识。
- [x] 在 `macos/PngCut/App/AppModel.swift` 保存和读回后缀；使每个 `OutputPlanner` 使用当时已保存的值。运行相关测试。
- [x] 在 `macos/PngCut/Views/SettingsDrawerView.swift` 增加输入、预览、校验提示和覆盖禁用状态；补充 `macos/PngCutUITests/PngCutUITests.swift` 并更新 `README.md`。
- [x] 执行 140 项 macOS 单元测试。UI 测试已通过类型检查，运行需具备可用的 Xcode 环境。

交付使用当前分支；打包时创建独立预览版，并校验从 GitHub 下载的 DMG。

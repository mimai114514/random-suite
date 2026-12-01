# Random Suite

Monorepo for the Random project family.

## Structure

```
├── random-desktop/   Flutter Windows app — desktop random tool
├── random-floating/  .NET 8 WPF app — floating random tool
└── .github/
    ├── workflows/
    │   ├── build.yml        CI（PR / main 构建与测试）
    │   └── release.yml      tag 驱动的发布流程
    └── installer/
        ├── installer.iss    Inno Setup script
        └── publish.ps1      One-click local build & package
```

## Build

### CI

Push to `main` / pull request triggers three jobs:
- **build-desktop** — Flutter analyze、test 与 Windows build
- **build-floating** — .NET 8 publish
- **build-installer** — Inno Setup packages both into a single installer（仅验证打包）

推送 `v*` tag 时由 `release.yml` 单独执行签名与发布。

### Local (one-click)

```powershell
.\github\installer\publish.ps1
```

Requires: Flutter SDK, .NET 8 SDK, Inno Setup 6.

## Releases

Download the latest installer from [Releases](https://github.com/mimai114514/random-suite/releases).

发布新版本时推送 `vX.Y.Z` tag 即可。`Release` 工作流会：

- 校验 tag 版本号，并在构建时注入到 `pubspec.yaml` 与 `installer.iss`（不回写仓库）
- 构建 Flutter 桌面端、签名 .NET 悬浮窗
- 使用 Inno Setup 打包安装器
- 从 [`CHANGELOG.md`](CHANGELOG.md) 提取对应版本说明并创建 GitHub Release；带 `-` 的版本自动标记为预发布

## 匿名使用统计

Random Desktop 会发送匿名使用数据，用于了解实际使用情况：

- 每天最多一次心跳，以及每次抽取事件
- 只包含：随机安装 ID、应用版本、操作系统/架构、渠道、事件名
- 不包含：抽取内容、列表名、文件路径、账号或设备标识
- 关闭方式：设置环境变量 `DO_NOT_TRACK=1` / `TALLY_DISABLED=1`，或构建时加 `--dart-define=TALLY_DISABLED=true`
- 安装 ID 在首次运行时随机生成，仅保存在本地；Debug 构建默认不上报

## 更新检查

关于页提供「自动检查更新」开关和手动检查入口，通过 GitHub Releases API 获取最新版本；发现新版本后可跳转到 Release 页面下载安装器。

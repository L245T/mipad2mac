# 公开源码与发布流程

公开仓库：`https://github.com/L245T/mipad2mac`

## 公开文件范围

- **包含**：源码（`Sources/`）、测试（`Tests/`）、通用HID描述符（`Fixtures/`）、`Package.swift`、MIT许可证、公开文档、构建脚本、v8图标资源与赞助原图（`assets/sponsor/`）。
- **排除**：私钥/证书/密码、个人路径与账户信息、原始诊断与日志、构建产物（`dist/`、`.build/`）、本地协作与Idea文档。

导出审查快照：

```sh
python3 scripts/export-source.py /tmp/mipad2mac-public-source
```

本地开发仓库（`main`）与公开同步仓库（`master`）分别维护，上传前逐项检查差异。

## 版本号与构建产物

- App只显示应用版本号（`CFBundleShortVersionString`），保留原生数字构建号（`CFBundleVersion`），不写入源码摘要或Git提交号。
- 正式DMG命名：`MiPad2Mac-<版本>.dmg`。
- Beta DMG命名：`MiPad2Mac-<版本>-beta.<公开短SHA>.dmg`（短SHA取自公开仓库`master`提交，至少7位；已有`-beta.N`后缀时不重复添加`beta`）。
- 校验文件为同名`.dmg.sha256`，只包含SHA-256值与文件名。

构建带公开提交校验的DMG：

```sh
MIPAD_REVISION_REPO=/path/to/public-checkout MIPAD_REQUIRE_GIT_REVISION=1 bash scripts/build-dmg.sh
```

制作Beta包时附加`MIPAD_BETA=1`。`MIPAD_OUTPUT_DIR`可指定独立输出目录，`MIPAD_APP_PATH`可复用已构建好的`MiPad2Mac.app`。

## DMG安装窗口布局

打包使用`dmgbuild 1.6.7`生成Finder布局（左侧App、右侧Applications、中间箭头、下方安装说明）及双分辨率背景：

```sh
python3 -m venv .build/dmg-tools
.build/dmg-tools/bin/pip install 'dmgbuild==1.6.7'
MIPAD_DMGBUILD="$PWD/.build/dmg-tools/bin/dmgbuild" bash scripts/build-dmg.sh
```

## 更新检查规则

- 稳定版渠道只看正式Release，排除草稿与预发布；Beta渠道包含正式版与预发布版。
- 版本按SemVer语义排序，同版本不同构建号不触发更新提醒。
- 日常源码同步不升版本号、不打标签、不创建Release；正式发布时同步更新版本号、`CHANGELOG.md`、DMG与校验文件。

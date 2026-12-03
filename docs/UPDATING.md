# 应用内更新

更新检查访问固定GitHub仓库`L245T/mipad2mac`，支持稳定版与Beta渠道。自动检查默认关闭，可选每天、7天或30天；后台检查只提示新版本，不自动下载或安装。

## 当前状态

客户端已内置下载、清单验签、独立安装助手（`MiPad2MacUpdater`）、启动回执与失败恢复流程。由于生产Ed25519公钥与可信发布清单尚未启用，当前版本仍通过GitHub Release页面手动下载安装。

启用生产清单后，升级流程为：在「关于 → 版本更新」主动下载 → 流式校验SHA-256与Ed25519签名 → 确认「安装并重新打开」 → 主程序正常退出并释放输入接口 → 助手替换应用包并按原路径重启。

## 可信发布清单（`mipad2mac-update.json`）

清单封装字段：

| 字段 | 含义 |
| --- | --- |
| `payloadBase64` | 原始UTF-8 JSON载荷字节的Base64 |
| `signatureBase64` | 针对原始字节的64字节Ed25519签名 |
| `keyID` | 客户端预置信任表中的公钥编号 |

验签在JSON解析前直接针对原始字节执行。载荷字段要求：

| 字段 | 要求 |
| --- | --- |
| `schemaVersion`、`installerProtocol` | 整数1 |
| `repository`、`bundleIdentifier` | `L245T/mipad2mac`、`org.mipad2mac.app` |
| `releaseID`、`tag` | 与所选GitHub Release一致 |
| `applicationVersion`、`buildNumber` | 与包内版本、构建号一致，且高于当前版本 |
| `channel` | `stable`或`beta`（稳定渠道不接收预发布） |
| `assetID`、`assetName`、`byteLength` | 绑定最终DMG附件，以`MiPad2Mac-`开头、`.dmg`结尾 |
| `sha256` | 最终DMG的64位小写十六进制SHA-256 |
| `minimumOS`、`architectures` | 与包内声明及当前系统/架构兼容 |
| `publicationSequence` | 单调递增正整数，防降级/重放 |
| `targetIdentityProfile` | 固定为`developer-id-v1` |

任何校验不通过项均自动回退到手动下载。

## 下载、替换与恢复约束

- 体积上限：清单64KiB、载荷32KiB、DMG 1GiB；下载写入私有缓存并按块计算SHA-256。
- 下载源只允许精确的GitHub及附件CDN域名，每次跳转重新校验。
- 只读挂载DMG，校验唯一`MiPad2Mac.app`的签名、Hardened Runtime、时间戳、Gatekeeper与嵌套助手后，在同卷执行原子替换并保留旧版备份。
- 新版重启完成核心初始化后写入回执；若60秒内未确认初始化，则保留备份供用户在关于页查看记录或手动恢复。替换与恢复均保留用户偏好（`org.mipad2mac.app`）。

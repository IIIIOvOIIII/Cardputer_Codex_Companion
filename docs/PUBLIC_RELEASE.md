# Cardputer Codex Companion 公共发布

## Factory 1.5.0 和 Launcher 1.5.0l 构建制品

`release/product-release.json` 是机器可读清单。公共发布包含：

- `Cardputer-Codex-Companion-1.5.0-factory.bin`：从 `0x0` 刷写的
  Factory 完整镜像；
- `Cardputer-Codex-Companion-1.5.0-app.bin`：仅升级 Factory 应用分区，
  地址 `0x20000`；
- `Cardputer-Codex-Companion-1.5.0l-launcher-fresh.bin` 仅用于无 assets 的新装
- `Cardputer-Codex-Companion-1.5.0l-launcher-upgrade.bin` 用于已有足额 assets 的 SD 升级
- `CardputerCompanion-mac-installer/`：macOS App、Agent、HAL 和 AudioBridge；
- `CardputerCompanion-1.5.0-windows-x64-setup.exe`；
- Windows amd64/ARM64 可移植 ZIP；
- `CardputerCompanion-1.5.0-web-installer.zip`；
- `1.5.0-SHA256SUMS`。

## 安全边界

公共完整镜像不包含 Wi‑Fi SSID/密码、设备 PIN、Agent pairing、私有 NVS 或本机
证书。首次启动由 Cardputer 本地向导配置 Wi‑Fi，HTTPS 身份和 PIN 在设备首次
启动时生成。Machine Agent 只在局域网内连接，产品不提供离开局域网的远程控制。

发布门禁扫描所有 refs、reflog commits、保留的不可达对象、当前源码和最终
制品；报告只显示计数和位置，不打印候选 secret。以下内容禁止进入公共制品：

- `build/private/`、`dist/private/`；
- Wi‑Fi NVS blob、私有 full image；
- PIN、LAN 地址、内部域名或用户目录；
- 音频采样内容。

## 构建

需要 ESP-IDF 5.5、Swift 6、Go、NSIS、CMake、Python/uv：

```bash
scripts/verify_product_release.sh
cd dist && shasum -a 256 -c 1.5.0-SHA256SUMS
```

门禁覆盖 Python、正常与 sanitizer host、ESP-IDF clean build、内存门槛、Web
嵌入资源、Swift 产品测试、HAL/签名、Go/race、Windows 双架构、NSIS、
通用固件无私有 provisioning、版本一致性、制品 allowlist 和 SHA-256。

## 刷写与验证

Factory 安装会替换 M5Launcher 及设备配置：

```bash
python -m esptool --chip esp32s3 -b 460800 \
  --before default_reset --after hard_reset \
  write_flash 0x0 dist/Cardputer-Codex-Companion-1.5.0-factory.bin
```

Launcher 的两种文件均为 `0x621000` 字节。`0x620000` 是安装文件中
`assets` 的偏移，设备上的地址由 Launcher 分配。新装包以 `CCC-INIT`
开头，后续为 FF。升级包整个扇区为 FF，依赖 3.1.0 的 SD Update 跳过
该扇区并复用已有分区。旧小分区需先备份后扩容。
详见[安装说明](../README.zh-CN.md#launcher-150l)。

自动构建不会擅自刷写设备。
macOS 真机 HIL 与 Windows 真机安装/HIL 是独立运行门禁；没有对应硬件证据时，
发布报告必须明确标记 pending，不得由交叉编译或静态测试替代。

## 1.5 版本验证

运行 `scripts/test_product_interop.sh`，用 Swift 与 Go 生成完整快照，由固件的 C++ 实现逐条解析并确认动作。
通信规则见 [v2](../protocol/product-v2/README.md)。公开构建关闭 USB 测试控制。发布前分别核验
`1.5.0-SHA256SUMS` 和 `1.5.0l-SHA256SUMS`，后者仅含两个 Launcher 文件。
设备连接后依照[实机验证清单](VALIDATION_150.md)记录各平台结果。测试版保留在预发布渠道。

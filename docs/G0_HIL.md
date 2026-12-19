# G0 实验室验证

公开 Factory 与 Launcher 固件只接受实体 G0，测试命令只在启用
`CARDPUTER_ENABLE_HIL` 的实验室固件内编译。公开固件用实体按键做冒烟测试。
下面的专用构建供受控测试设备使用，禁止发布、打包或覆盖现有设备的数据。
依赖项目锁定的 ESP-IDF、macOS 开发工具以及 Python 3.11。

## 准备

在仓库根目录构建独立的 Factory 测试应用和 macOS 观测程序。

```bash
(
  cd firmware
  ../scripts/phase0/idf.sh -B build/hil \
    -D SDKCONFIG="$PWD/build/hil/sdkconfig" -D CARDPUTER_ENABLE_HIL=ON build
)
mkdir -p build/hil
xcrun clang -Wall -Wextra -Werror -framework Foundation -framework IOKit \
  scripts/product/g0_host_probe.m -o build/hil/g0_host_probe
```

仅在已按实验室流程安装测试固件并确认分区布局的机器上运行。
USB 串口需要独占，键盘需在当前 Mac 上配对，Agent 音频状态需为 READY。
确保已明确允许测试录音，并在空白测试环境中运行，避免触发工作应用的快捷键。
macOS 可能需要为测试终端或程序授权输入监控。观测程序只匹配一台名为
`Cardputer Codex` 的键盘，仅在当轮比较配置的组合键及释放，返回结果不含键值。

## 执行

用实际端口和设备 URL 设置环境变量。脚本交互询问 PIN，默认使用已配对
Mac Agent 私有配置中的证书指纹，也可用 `--certificate-sha256` 显式指定预先核验的设备叶证书 SHA-256。证书不匹配时会在发送 PIN 前停止。

```bash
python3 scripts/product/run_g0_dual_action_hil.py \
  --port "$CARDPUTER_PORT" --device-url "$CARDPUTER_URL" --iterations 20
python3 scripts/product/run_g0_dual_action_hil.py \
  --port "$CARDPUTER_PORT" --device-url "$CARDPUTER_URL" --disabled \
  --output build/hil/g0-mic-only.json
```

每轮分别验证入队、BLE 发送成功、主机实际收到按下及释放、麦克风稳定切换。
发生组合键失败时仍允许停止录音。检查无重启、HID 队列无新增失败，G0 任务
剩余栈至少 768 字节。禁用组合键时只应切换麦克风。结束后核对原设置已恢复，
麦克风已停止。未运行以上流程时，保留硬件待验收标记。

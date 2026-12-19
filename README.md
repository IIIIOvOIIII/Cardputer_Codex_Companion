[简体中文](README.zh-CN.md)

# Cardputer Codex Companion

Cardputer Codex Companion turns an [M5Stack Cardputer](https://docs.m5stack.com/en/core/Cardputer) into a LAN-only Codex remote display, a programmable Bluetooth keyboard, and an optional wireless microphone for macOS.

[Launcher 1.5.0l Beta](https://github.com/IIIIOvOIIII/Cardputer_Codex_Companion/releases/tag/v1.5.0l) · [Factory 1.5.0](https://github.com/IIIIOvOIIII/Cardputer_Codex_Companion/releases/tag/v1.5.0) · [Firmware downloads and installer](https://iiiiovoiiii.github.io/Cardputer_Codex_Companion/web-installer/)

**Keeping M5Launcher?** [Choose Upgrade or Fresh](#launcher-150l) before copying a file to your SD card. The Factory installer removes M5Launcher.

**Recommended companion: [Type4Me](https://github.com/joewongjc/type4me).**

> **1.5.0 and 1.5.0l are prereleases awaiting hardware validation.** Use the matching GitHub Release downloads. The live installer may serve an older stable build. Upgrade the Agent with the firmware. Legacy Mac configurations need explicit pairing using `./install.sh install --re-pair` after verifying the device. Allow Local Network access. Changing the PIN revokes the previous PIN immediately. Sign in and pair each host again. Approvals and interruptions require a matching confirmed target. See the [validation checklist](docs/VALIDATION_150.md).

## Overview

The firmware combines four roles:

- a standard Bluetooth Low Energy HID keyboard;
- a 240×135 animated Codex companion and session-status display;
- an authenticated HTTPS configuration console on the local network;
- a Machine Agent endpoint for Codex sessions, actions, pet sync, Unicode input, and—on macOS—microphone audio.

The public firmware contains no Wi-Fi credentials, device PIN, pairing data, private certificate, or remote-control service. A new device is commissioned entirely on the Cardputer and remains accessible only from its LAN.

## Features

- Complete 56-key Cardputer keyboard scanning with BLE HID reports.
- Four-layer keyboard profiles with pass-through keys, HID shortcuts, UTF-8 strings, multi-step sequences, device actions, and Codex actions.
- Direct HID output for shortcuts such as `Alt+V`; no Machine Agent is required for HID-representable shortcuts or ASCII text.
- Authenticated Web editor for key mappings, Wi-Fi, PIN, profiles, pets, display settings, and timing.
- Persistent eight-digit PIN that changes only when explicitly rotated.
- Codex session title, model, Fast mode, thinking level, approvals, inputs, and available limits on the device display.
- Five device pages: Pets, Device, Codex, Sync, and Settings.
- User-selectable animated pets at roughly 2–3 frames per second.
- Device-led first-run setup for Wi-Fi, BLE pairing, and Machine Agent installation.
- Encrypted BLE Unicode transport for Chinese and other non-HID text on macOS.
- Encrypted 24 kHz IMA-ADPCM microphone transport to the macOS virtual input device.
- Reproducible public release gate with host tests, sanitizers, firmware memory checks, platform tests, artifact allowlisting, checksums, and an all-history credential audit.

## Supported Platforms

| Component | Supported target | Notes |
| --- | --- | --- |
| Firmware | M5Stack Cardputer / ESP32-S3 | Required |
| BLE keyboard | macOS, Windows, iPadOS, iOS, and other BLE HID hosts | Native HID path |
| Machine Agent | macOS 14 or later | Full feature set |
| Machine Agent | Windows 10 22H2 / Windows 11 | Codex state/actions and pet sync |
| Bluetooth microphone | macOS only | Installs a HAL driver and AudioBridge |
| Unicode GATT injection | macOS only | Windows support is not included in 1.5.0 |

The firmware does not provide Internet or out-of-LAN Codex control.

## Firmware Installation

### Launcher 1.5.0l

Open **PMan** in M5Launcher 3.1.0. Look for Companion’s dedicated `assets` partition of type `data/SPIFFS`. Back up your device before changing any partition.

| What you see in PMan | Download | In the Launcher SD menu |
| --- | --- | --- |
| Companion is installed and `assets` is at least **1,920 KiB** | [**Upgrade** · Keep existing data](https://github.com/IIIIOvOIIII/Cardputer_Codex_Companion/releases/download/v1.5.0l/Cardputer-Codex-Companion-1.5.0l-launcher-upgrade.bin) | Select **Update** for the existing app. This preserves pets and profiles. |
| First installation and **no** `assets` partition | [**Fresh** · New installation](https://github.com/IIIIOvOIIII/Cardputer_Codex_Companion/releases/download/v1.5.0l/Cardputer-Codex-Companion-1.5.0l-launcher-fresh.bin) | Select **Install**. Fresh writes the first sector and can overwrite existing pet data. |

**If you see `TOO SMALL`, stop before installing.** The older 1.3.5l image could leave only 448 KiB. Upgrade reuses the existing partition without enlarging it. Back up the full flash and expand `assets` to **1,920 KiB** (`0x1E0000`) in PMan, keeping its start unchanged. Stop if any other partition would move or overlap, or if the existing partition is missing, shared or of the wrong type. Once the layout is correct, use **Upgrade**.

1. Download only the file for your layout. Compare its SHA-256 with the matching filename in [1.5.0l-SHA256SUMS](https://github.com/IIIIOvOIIII/Cardputer_Codex_Companion/releases/download/v1.5.0l/1.5.0l-SHA256SUMS). On macOS, run `shasum -a 256` followed by the downloaded filename.
2. Copy the file to the SD card. If **Update** is missing, put the upgrade file in a separate folder using the previous installation filename. Keep the original file. Avoid restoring an old backup over live data.
3. After reboot, confirm **1.5.0l** and **STORAGE:READY** on the device status page.

Use the SD menu for these images. Never flash either merged file directly over USB. The 2.8.0 allocation logic was checked in source only. See the [hardware verification report](docs/validation/launcher-310-assets-137l.md).

### Factory 1.5.0

**This removes M5Launcher** and resets Wi-Fi, PIN, keyboard profiles, pets, onboarding state and BLE pairing. Back up the device first.

The simplest route is the
[project Web Serial installer](https://iiiiovoiiii.github.io/Cardputer_Codex_Companion/web-installer/)
in desktop Chrome or Edge over HTTPS. Connect the Cardputer by USB and select
**Install Factory Firmware 1.5.0**.

To flash from a terminal, install Python 3 and
[esptool](https://docs.espressif.com/projects/esptool/en/latest/esp32s3/installation.html),
then replace the port with the one shown on your computer.

macOS example:

```bash
python3 -m esptool --chip esp32s3 \
  --port /dev/cu.usbmodemXXXX -b 460800 \
  --before default_reset --after hard_reset \
  write_flash 0x0 Cardputer-Codex-Companion-1.5.0-factory.bin
```

Windows example:

```powershell
py -m esptool --chip esp32s3 `
  --port COM5 -b 460800 `
  --before default_reset --after hard_reset `
  write_flash 0x0 Cardputer-Codex-Companion-1.5.0-factory.bin
```

The Factory image deliberately leaves Wi-Fi configuration erased and replaces
the whole previous flash layout, including M5Launcher.

### State-preserving Factory upgrade

Only a device already using the official Factory layout may preserve PIN,
Wi-Fi, profiles, pets, onboarding state, and BLE bonds by flashing the
versioned application image at the fixed offset `0x20000`:

```bash
python3 -m esptool --chip esp32s3 \
  --port /dev/cu.usbmodemXXXX -b 460800 \
  --before default_reset --after hard_reset \
  write_flash 0x20000 Cardputer-Codex-Companion-1.5.0-app.bin
```

Never write the application-only image at `0x0`, and never use this
fixed-offset command on an M5Launcher or unknown partition layout.

## First-Run Setup

A blank device must pass three gates. Normal HID output and the regular Web console remain disabled until setup is complete.

1. **Connect Wi-Fi on the Cardputer.** The device scans nearby networks. Use `;` and `.` to move, Enter to select, and the backtick key to go back. Enter the Wi-Fi password on the Cardputer; it is masked and is persisted only after the device receives an IP address. Hidden SSIDs are supported.
2. **Pair Bluetooth from the computer.** Open the host Bluetooth settings and pair **Cardputer Codex**. If a passkey is requested, enter it on the Cardputer and press Enter. Setup advances only after an authenticated bond and a live HID subscription exist.
3. **Install and pair the Machine Agent.** Use the device IP and the eight-digit PIN displayed on the Cardputer. The first authenticated heartbeat completes setup.

After setup, open `https://CARDPUTER_IP/`, accept the device-generated local certificate, and sign in with the same PIN.

## Machine Agent

The Agent runs Codex locally through `codex app-server --listen stdio://`, syncs session state to the Cardputer, and forwards authenticated Codex actions. Pairing records the Cardputer certificate fingerprint so an unexpected certificate change is rejected.

### macOS

From a source checkout, use the installer at the project root:

```bash
./install.sh install
./install.sh status
```

If `dist/CardputerCompanion.app` is absent, `install` builds it before
dispatching to the protected Python installer. `status` and `uninstall` never
trigger a build.

The prebuilt `CardputerCompanion-mac-installer` release directory exposes the
same commands:

```bash
cd CardputerCompanion-mac-installer
./install.sh install
./install.sh status
```

The installer interactively requests the Cardputer IPv4 address and device
PIN. Enter only the address, for example `192.168.1.195`; the installer adds
HTTPS itself. The PIN is masked and stored in a mode-`0600` configuration file;
it is never placed in the command line, LaunchAgent plist, or logs. macOS
elevation is requested with an explicit administrator-password prompt that
states whether the microphone driver is being installed, removed, or Core
Audio is being restarted.

The installation contains:

- `~/Applications/CardputerCompanion.app`;
- a per-user LaunchAgent;
- `Cardputer Codex Microphone` Core Audio HAL driver;
- the privileged AudioBridge required by the virtual microphone.

For low-level audio diagnosis only:

```bash
CardputerCompanion.app/Contents/MacOS/cardputer-companion doctor audio
sudo CardputerCompanion.app/Contents/MacOS/cardputer-companion \
  install-audio-driver
sudo CardputerCompanion.app/Contents/MacOS/cardputer-companion \
  uninstall-audio-driver
```

Uninstall the runtime while keeping pairing configuration and logs:

```bash
./install.sh uninstall
```

Uninstall removes the HAL, AudioBridge, LaunchAgent, and App, then verifies
that a restarted Core Audio process no longer enumerates the virtual
microphone.

Perform a clean uninstall, including pairing configuration and logs:

```bash
./install.sh uninstall --purge
```

### Windows

On Windows x64, run:

```text
CardputerCompanion-1.5.0-windows-x64-setup.exe
```

The per-user installer writes to `%LOCALAPPDATA%\CardputerCodexCompanion`, creates a least-privilege logon Scheduled Task, and adds Pair Device, Status, Doctor, and Uninstall shortcuts to the Start Menu. It does not install a driver or Windows service and does not require administrator rights.

For Windows ARM64, extract `CardputerCompanion-1.5.0-windows-arm64.zip` and run:

```text
cardputer-agent.exe pair
cardputer-agent.exe status
cardputer-agent.exe doctor
```

The PIN is masked and protected with Windows DPAPI for the current user. Uninstall from **Installed apps** or the Start Menu. Windows uninstall removes the Agent, task, configuration, logs, shortcuts, and uninstall registration.

Windows 1.5.0 does not include Unicode GATT injection or the Bluetooth microphone.

## Web Console and Device Controls

Browse to `https://CARDPUTER_IP/` and authenticate with the device PIN.

- Click a physical key to edit its actual action.
- Capture a shortcut by focusing the shortcut field and pressing the desired combination.
- UTF-8 string actions support Chinese and other Unicode text through the macOS Agent.
- Settings can rotate the PIN, change Wi-Fi, switch profiles, tune display behavior, and select pets.

Device navigation:

- `Fn+;` / `Fn+.`: up/down;
- `Fn+,` / `Fn+/`: previous/next page;
- bare `; . , /` plus Enter: navigate Settings;
- backtick: cancel the current editor or return from any non-pet page;
- G0 short press: start/stop the macOS microphone after the audio link is ready.

Keys are forwarded to BLE HID only from the Pets page. BLE passkey entry always has the highest input priority.
G0 short press is the only recording control. After a reboot, disconnect, or
Agent exit, the microphone returns to READY and does not automatically resume
recording. The Pets status markers `B/W/M` report BLE, Wi-Fi, and authenticated
Machine Agent connectivity.

## Build and Verification

Prerequisites include ESP-IDF 5.5.4, CMake, Python 3.11 with `uv`, Swift 6, Go, and NSIS.

Build only the two Launcher images with `scripts/package_product_firmware.sh --launcher-only`.

Run the complete public release gate:

```bash
scripts/verify_product_release.sh
```

Useful focused checks:

```bash
PYTHONPATH=. uv run pytest -q
cmake -S firmware/test/host -B build/product-host
cmake --build build/product-host -j
ctest --test-dir build/product-host --output-on-failure
scripts/build_web_assets.py --check
```

The complete gate builds:

- `dist/Cardputer-Codex-Companion-1.5.0-factory.bin`;
- `dist/Cardputer-Codex-Companion-1.5.0-app.bin`;
- `dist/Cardputer-Codex-Companion-1.5.0l-launcher-fresh.bin`
- `dist/Cardputer-Codex-Companion-1.5.0l-launcher-upgrade.bin`
- `dist/cardputer_codex_companion-full.bin`;
- `dist/cardputer_codex_companion.bin`;
- `dist/CardputerCompanion-mac-installer/`;
- Windows x64 installer and amd64/ARM64 portable archives;
- `dist/CardputerCompanion-1.5.0-web-installer.zip`;
- `dist/1.5.0-SHA256SUMS`.

See [PUBLIC_RELEASE.md](docs/PUBLIC_RELEASE.md) for the security and artifact boundary and [WINDOWS_AGENT.md](docs/WINDOWS_AGENT.md) for Windows-specific details.

## Security and Privacy

- Device control is LAN-only and PIN-authenticated.
- Public firmware contains no Wi-Fi, PIN, pairing, or private certificate data.
- Wi-Fi passwords and PINs are never logged.
- HTTPS uses a device-generated P-256 identity.
- Agent pairing pins the device certificate fingerprint.
- Public release checks inspect Git refs, reflogs, retained unreachable objects, current files, and artifacts without printing candidate secrets.
- `build/private/`, `dist/private/`, private NVS blobs, audio captures, and credential-bearing images are forbidden release inputs.

Please report security issues privately to the repository owner rather than opening a public issue with credentials or logs.

## Author

Created and maintained by **Lynx** ([hi@iam.lc](mailto:hi@iam.lc)).

## License

Copyright 2026 Lynx.

Licensed under the [Apache License 2.0](LICENSE).

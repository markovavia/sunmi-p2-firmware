[Русский](README.md) | **English**

# Sunmi P2 (T6900) firmware — install from scratch

**Stock** firmware for the **Sunmi P2 (T6900, MediaTek MT6739, 8 GB eMMC)** payment terminal, Android 7.1.1
(build B1691), plus scripts that install it in one run. All original Sunmi apps stay in place, as shipped from the
factory. Only the restrictions are removed:

- **install any app**: unknown sources are enabled; the **Aurora Store** app store is optional;
- **no password on Settings**: Sunmi Toolbox, which sets it, is disabled (it stays in the system and can be re-enabled with one command);
- **no Sunmi security mode**: with root it is lifted automatically on every boot, without root — once during setup;
- **root** (Magisk 30.7) — optional;
- **Sunmi OTA updates are disabled**, so an official update cannot overwrite the unlocked firmware.

### Variants

At the start `flash.cmd` asks what to install on top of the stock firmware:

| Variant | Root (Magisk) | Aurora Store | Command-line switches |
|---|---|---|---|
| 1 | yes | yes | `flash.cmd` (default) |
| 2 | no | yes | `flash.cmd -NoRoot` |
| 3 — closest to factory | no | no | `flash.cmd -NoRoot -NoAurora` |

Without root the same boot image is used, minus Magisk: the script removes it using the copy of the original files that
Magisk itself kept inside the image (`.backup`), and restores the factory adb security settings (`ro.secure=1`,
`ro.adb.secure=1`, `ro.debuggable=0`, as in stock P2 boot images). The kernel itself is not changed. APKs can be
installed in every variant: unknown sources are enabled, so you can open the file in a file manager or use `adb install`.

Without root the script cannot lift the Sunmi security mode on every boot — it does it once during setup. If the Sunmi
banner comes back after a reboot, run `scripts\setup.ps1` again (or install variant 1).

> The images in [Releases](../../releases) were taken from a working device and tested on a real terminal. The firmware
> fits most Sunmi P2 (T6900) units with 8 GB eMMC. Before flashing, the script always makes a full backup of the device.

## Requirements

- A **Windows 10/11** PC with internet access.
- A **USB cable** and the terminal itself **with its battery**.
- About **10 GB** of free disk space.

The script installs Python, the UsbDk driver, mtkclient and adb by itself (with your consent).

> The installer's messages are in Russian. Yes/no questions accept `y` / `yes`; menus are answered with a number.
> Each step is described below, so you can follow along.

## Installation

1. Download the repository: green **Code → Download ZIP** button, then unpack it. Preferably to a path without spaces, e.g. `C:\p2`.
2. Run **`flash.cmd`** and follow the prompts.

The script goes through four steps:

| Step | What happens | Device |
|---|---|---|
| 1. Preparation | installs a Python environment with mtkclient, the UsbDk driver, adb | not needed |
| 2. Backup | reads **all partitions** of the device except the large system ones into `backups\` | **BROM** mode |
| 3. Flashing | writes the partition table, images, empty data partitions, restores your personal partitions, unlocks the bootloader | **BROM** mode |
| 4. Setup | unknown sources, disables Toolbox and OTA, lifts the security mode; Magisk and Aurora Store if selected | USB, Android booted |

### How to enter BROM mode

1. Remove the battery (the device is off).
2. Hold the **function key** — it is above the power button. The P2 has no volume buttons.
3. While holding it, connect the USB cable to the PC.
4. Release it when mtkclient reports that the device was found.

After each BROM session the device disconnects — enter BROM again for the next step.

### Automatic and manual mode

At the start `flash.cmd` asks for the mode:

| | Automatic | Manual |
|---|---|---|
| BROM sessions | 2: backup and flashing | one per command: 3 for the backup, ~11 for flashing |
| How it runs | all commands in one session | step by step, as in the original recovery: partition table → bootloader → tee and modem → recovery → system → boot → empty data → your personal partitions → erase service partitions → unlock |
| If a step fails | run flashing again | retry that exact step, skip it or exit |

You can set the mode directly: `flash.cmd -Mode Auto` or `flash.cmd -Mode Manual`.

In both modes the script also saves the same commands as a ready-made list, so you can run them fully by hand, one by
one (each one is a separate BROM session):

- `work\manual-backup-commands.txt` — backup;
- `work\manual-flash-commands.txt` — flashing (appears after the images are downloaded).

The command format is the same one used to recover the terminal:

```bash
& $py $mtk w tee1,tee2,md1img,md1dsp tee1.bin,tee2.bin,md1img.bin,md1dsp.bin
```

## Restore a single partition

Every partition is a separate archive in [Releases](../../releases) (`lk.bin.gz`, `tee1.bin.gz`, `system.bin.gz` …),
so you can restore only the one that is lost, without reflashing everything. The script makes it easier: it downloads
only the file you need, verifies its checksum and writes it.

```bash
powershell -ExecutionPolicy Bypass -File scripts\write-partition.ps1 -List
```
```bash
powershell -ExecutionPolicy Bypass -File scripts\write-partition.ps1 -Partition lk,lk2
```

- **`proinfo`** (serial number) — from a template: the serial number is printed on the sticker under the battery.
  ```bash
  powershell -ExecutionPolicy Bypass -File scripts\write-partition.ps1 -Partition proinfo -Serial PB12345A67890
  ```
- **`nvram`, `nvdata`, `nvcfg`, `protect1/2`, `persist` and other personal partitions** — only from **your own** file
  (`-File`), e.g. from the backup in `backups\<date>\parts\`. They are not in the release: they hold the IMEI, MAC
  addresses and calibration of a specific device. Someone else's IMEI is a duplicate that the network may block, and
  changing an IMEI is illegal in many countries.
- **`boot`** — the release contains the rooted boot image; `-Partition boot -NoRoot` writes the same image without Magisk.
- `-DownloadOnly` — only download the file to `work\single\`, without writing anything. Ready-made commands for manual
  writing are in `work\manual-partition-commands.txt`.

## Personal data and the backup

The `proinfo`, `nvram`, `nvdata`, `nvcfg`, `protect1/2`, `sec1` and `seccfg` partitions hold **the serial number, IMEI
and radio calibration of your particular device**. They are not in the release and cannot be: someone else's would
break cellular, Wi-Fi and activation.

That is why the script:

- **always first** makes a backup into `backups\<date>\` — keep this folder somewhere safe;
- after writing the new partition table, **puts your personal partitions back** from this backup;
- recreates `seccfg` with an mtkclient command for your device (an unlocked bootloader is required for the modified boot
  image: it contains your PC's ADB key, and in variant 1 also root).

More about the partitions and where each image comes from — in [docs/partitions.md](docs/partitions.md) (in Russian).

## If something goes wrong

A MediaTek device is almost impossible to brick for good: BROM mode is burned into the chip and always works.
Common situations and fixes are in [docs/troubleshooting.md](docs/troubleshooting.md) (in Russian).

Individual steps can be run by hand (`-Mode Manual` — step by step):

```bash
powershell -ExecutionPolicy Bypass -File scripts\backup.ps1 -Mode Manual
```
```bash
powershell -ExecutionPolicy Bypass -File scripts\flash.ps1 -Mode Manual
```
```bash
powershell -ExecutionPolicy Bypass -File scripts\setup.ps1
```

## Important

- This firmware is **unofficial**. Unlocking the bootloader (required in every variant, even without root) disables
  Sunmi payment functions: the terminal stops being a payment device, and a Sunmi risk warning may appear on screen.
  Use it only on your own device.
- Sunmi and MediaTek images are the property of their respective owners and are not covered by this repository's license.
- The repository scripts are licensed under MIT ([LICENSE](LICENSE)).

## Credits

This build relies on community work: the public P2 dump from the "ton" folder (video "Desbloqueando maquininha sunmi p2"),
Egor's images (XDA, thread "Sunmi P2-B P6900 Unblock"), Sunmi V2 stock firmware, [mtkclient](https://github.com/bkerler/mtkclient)
(bkerler), [Magisk](https://github.com/topjohnwu/Magisk), [Aurora Store](https://gitlab.com/AuroraOSS/AuroraStore).

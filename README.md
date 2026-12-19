# OpenWrt for the Adtran 854-v6

Build scripts and install notes for running OpenWrt on the Adtran SDG 854-v6, the router Xplore handed out with its service. Xplore told me to recycle mine. It's a MediaTek MT7622 with 1 GB of RAM, 4 GB of eMMC and two Wi-Fi 6 radios, so I put OpenWrt on it instead.

<img src="board.jpg" alt="854-v6 with the case open" width="400">

## Credit

Device support is Tomasz Maciej Nowak's patch series on the openwrt-devel mailing list, "mediatek: add support for Adtran SDG 854-6/v6" (June/July 2026). It wasn't merged into OpenWrt when I did this. This repo builds it and documents the install. If it gets merged, use the official images instead.

The build scripts and this README were written with help from Claude. The hardware work, debugging and install were done by hand on a real unit.

## Status

Tested on one 854-v6, hardware revision D5. The patch covers the 854-6 (no phone ports) with the same image. Not tested here.

| Feature | Status |
|---|---|
| 2.4 GHz and 5 GHz Wi-Fi 6 | Works |
| 4x gigabit LAN, 2.5G WAN | Works |
| USB 3.0 | Works |
| SFP port | In the patch, untested |
| Front RGB LED | Unreliable (known issue) |
| Bluetooth | Not supported |
| Phone (FXS) ports | Not supported |

## What's in the build

Standard OpenWrt with LuCI, plus:

- Full WPA3 with 802.11r roaming and mesh, band steering (usteer)
- USB storage (ext4, FAT, exFAT, NTFS, F2FS) and SMB file sharing
- WireGuard, SQM (CAKE), banIP
- AdGuard Home (ad blocking and encrypted DNS for the whole network)
- Dynamic DNS, UPnP, Wake-on-LAN
- Usage tracking (vnstat) and graphs (collectd)
- Cellular modem and phone tethering with failover (mwan3)
- relayd, Avahi mDNS reflector, SNMP, LuCI RPC for Home Assistant
- Mosquitto MQTT broker and an rsyslog collector for other devices' logs
- USB gadgets: RTL-SDR stick for 433 MHz sensors (rtl_433), Zigbee stick shared over the network (ser2net), printer server (p910nd)

The list is `EXTRA_PACKAGES` in `build-854v6.sh`. Names that don't exist in this OpenWrt version get reported and skipped. Every kernel module is also built as its own package in `out/packages`, so you can add hardware support later without rebuilding.

The rootfs partition is only about 78 MB, so the spare 3 GB FLASH partition gets turned into extroot for logs, AdGuard data and anything you add later. Setup for extroot and each service is in [SERVICES.md](SERVICES.md).

## Why there's a script

Building this isn't just `make`. The patches only exist on the mailing list, and the list archive mangles them: it rewrites every `@` as ` at ` (which breaks device tree node names like `memory@40000000`) and wrecks the whitespace in patch 2. So the script pulls patches 1 and 2 from the author's GitHub fork, takes 3 to 6 from the archive, and repairs the device tree on the way.

They also only apply to OpenWrt as of mid-July 2026. The script matches the `index` hashes in the patches against the git history to find the exact commit they were written against, then pins the package feeds to the same date. Current feeds on a July core don't build.

## Requirements

- macOS with Docker Desktop (tested on an Intel Mac), or Debian/Ubuntu
- A 3.3V USB to serial adapter (I used a CP2102)
- An Ethernet cable
- A couple of hours for the first build

## Building

macOS:

```
chmod +x build-854v6.sh build-on-mac.sh
./build-on-mac.sh
```

Give Docker at least 4 CPUs, 8 GB of RAM and 30 GB of disk. The source lives in a Docker volume because OpenWrt needs a case-sensitive filesystem and APFS usually isn't one.

Linux:

```
./build-854v6.sh
```

The terminal shows progress only. Full output goes to `out/logs/`. You get:

- `openwrt-mediatek-mt7622-adtran_sdg-854-6-initramfs-kernel.bin` - first boot over TFTP
- `openwrt-mediatek-mt7622-adtran_sdg-854-6-squashfs-sysupgrade.bin` - permanent install

## Serial console

JP1, a 2x2 right-angle header at the bottom edge of the board, beside the SFP cage. 3.3V, 115200 8N1.

<img src="jp1-pinout.jpg" alt="JP1 pinout" width="300">

Confirm GND with a meter first (continuity to the screw beside the header). Connect GND, TX and RX only. Leave 3.3V disconnected.

```
screen -L /dev/tty.usbserial-XXXX 115200
```

`-L` logs the session to `screenlog.0`. Keep it. It has the original U-Boot environment.

## Installing

### 1. U-Boot

The stock U-Boot is a 2014 MediaTek vendor build with a 2 second boot delay and `st` as the stop key. Type `st` repeatedly from the moment you power on until you get `MT7622>`. Run `printenv` and save the output. The original `bootcmd` is `run boot2`.

### 2. TFTP server (macOS)

Set the Mac's Ethernet to 192.168.1.10 / 255.255.255.0 and plug into a yellow LAN port. U-Boot already defaults to `ipaddr=192.168.1.1` and `serverip=192.168.1.10`.

Turn off the Mac's Wi-Fi. If your Wi-Fi is also on 192.168.1.x, the replies can go out the wrong interface.

```
sudo launchctl load -F /System/Library/LaunchDaemons/tftp.plist
sudo cp out/*854*initramfs* /private/tftpboot/fit-multi.itb
sudo chmod 644 /private/tftpboot/fit-multi.itb
```

### 3. Boot OpenWrt from RAM

```
setenv OpenWrt 'mmc init; mmc read ${loadaddr} 0x1600 0xafff; source ${loadaddr}:bootscript'
setenv bootcmd 'run OpenWrt'
saveenv
tftpboot ${loadaddr} fit-multi.itb
bootm ${loadaddr}
```

Nothing has been written to the eMMC yet.

### 4. Back up the eMMC

Don't skip this. `mfginfo` has your MAC addresses and serial.

OpenWrt won't allow SSH without a root password, so run `passwd` on the serial console first. Then:

```
ssh root@192.168.1.1 'dd if=/dev/mmcblk0 bs=1M' | gzip > 854v6-emmc-full.img.gz
ssh root@192.168.1.1 'dd if=/dev/mmcblk0p7' > 854v6-mfginfo.img
ssh root@192.168.1.1 'dd if=/dev/mmcblk0p3' > 854v6-nvram.img
ssh root@192.168.1.1 'dd if=/dev/mmcblk0p4' > 854v6-rf.img
```

The full image takes several minutes with no progress output.

### 5. Install

```
scp -O out/*854*sysupgrade* root@192.168.1.1:/tmp/
ssh root@192.168.1.1 'sysupgrade -T /tmp/*sysupgrade* && sysupgrade /tmp/*sysupgrade*'
```

`-O` because macOS `scp` defaults to SFTP and OpenWrt doesn't ship an SFTP server.

It reboots into OpenWrt. Go to http://192.168.1.1, set a password, and set up Wi-Fi with your country code. Future upgrades can go through LuCI.

## eMMC layout

From the stock bootloader's GPT dump. 512-byte sectors.

| # | Name | Start | Size | Contents |
|---|---|---|---|---|
| p1 | tee1 | 0x400 | 256 KiB | ARM Trusted Firmware |
| p2 | lk | 0x600 | 512 KiB | U-Boot |
| p3 | nvram | 0xA00 | 512 KiB | U-Boot environment |
| p4 | rf | 0xE00 | 1 MiB | RF data |
| p5 | boot | 0x1600 | 19.25 MiB | Kernel (OpenWrt FIT image) |
| p6 | res1 | 0xB000 | 77.75 MiB | OpenWrt rootfs + overlay |
| p7 | mfginfo | 0x31E00 | 256 KiB | MAC, serial, model |
| p8 | BOOT | 0x32000 | 512 MiB | Stock firmware images (FAT) |
| p9 | FLASH | 0x132000 | ~3.09 GiB | Stock config and data (ext4). Becomes extroot, see [SERVICES.md](SERVICES.md) |

## Troubleshooting

Everything below actually happened during my install.

| Symptom | Cause / fix |
|---|---|
| `lookup auth.docker.io: no such host` | The Mac has no internet. Usually Ethernet is still on the static TFTP address with no gateway. Set it back to DHCP for the build. |
| `T T T T ... Retry count exceeded` in U-Boot | U-Boot can reach the Mac but TFTP isn't answering. Turn off Wi-Fi, and test the server locally: `printf 'binary\nget fit-multi.itb /tmp/t.itb\nquit\n' \| tftp 127.0.0.1` |
| `Permission denied (publickey,keyboard-interactive)` | Set a root password with `passwd` on the serial console. |
| Only a `login:` prompt on serial | You missed the U-Boot window. Pull power and start typing `st` before plugging back in. |
| `[screen is terminating]` | The USB serial adapter dropped off. Check `ls /dev/tty.*` and reseat it. USB-C dongles can be flaky. |
| Adapter's power LED is on but it isn't in `ioreg -p IOUSB` | Power only, no data. Try another cable, port or dongle. |
| `Unexpected 'at'` from dtc | Device tree mangled by the list archive. The current script repairs it. |

## Reverting to stock

At the U-Boot prompt:

```
setenv bootcmd 'run boot2'
saveenv
```

If sysupgrade has already run, write the backup images back too. If you set up extroot, that includes p9, since extroot wipes the stock data on it.

## Disclaimer

No warranty. You can brick it. Not affiliated with Adtran or Xplore. Device support is Tomasz Maciej Nowak's work (GPL-2.0, same as OpenWrt). The scripts are MIT, see `LICENSE`.

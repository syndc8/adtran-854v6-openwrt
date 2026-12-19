# Services setup

Setup for the extra services in this build. Commands run on the router over SSH unless they say otherwise. Swap `192.168.1.1` for the router's address if you've changed it.

Do extroot first. The services keep their data under `/srv`, and without extroot that lands on the small internal overlay.

## Extroot on the FLASH partition

This turns the spare ~3 GB FLASH partition (p9) into the writable overlay. It wipes the stock data on that partition.

**1. Back it up.** If you took the full eMMC image during install, p9 is already in it. If not, from the Mac:

```
ssh root@192.168.1.1 'dd if=/dev/mmcblk0p9 bs=1M' | gzip > 854v6-flash-p9.img.gz
```

**2. Make sure p9 is FLASH.** Don't format anything until this prints `mmcblk0p9 PARTNAME=FLASH`:

```
for p in /sys/class/block/mmcblk0p*; do echo "$(basename "$p") $(grep PARTNAME "$p/uevent")"; done
```

**3. Format it and point the overlay at it:**

```
mkfs.ext4 -F -L extroot /dev/mmcblk0p9
eval "$(block info /dev/mmcblk0p9 | grep -o -e 'UUID="\S*"')"
uci -q delete fstab.extroot
uci set fstab.extroot='mount'
uci set fstab.extroot.uuid="$UUID"
uci set fstab.extroot.target='/overlay'
uci commit fstab
mount /dev/mmcblk0p9 /mnt
tar -C /overlay -cf - . | tar -C /mnt -xf -
umount /mnt
reboot
```

**4. Check it worked.** `df -h /overlay` should show about 3 GB. Then:

```
mkdir -p /srv/logs
/etc/init.d/rsyslog restart
```

**After a future sysupgrade** the router may boot on the small internal overlay again, because the new image has a different root UUID. `df -h /overlay` will show it. To switch back to extroot:

```
mount /dev/mmcblk0p9 /mnt && rm -f /mnt/etc/.extroot-uuid && umount /mnt && reboot
```

Settings on extroot are the ones from before the upgrade.

## AdGuard Home

Ad and tracker blocking for every device, with encrypted DNS upstream. This assumes the 854-v6 is an access point and another router hands out DHCP.

**1. Stop dnsmasq so AdGuard can have port 53.** As an access point it isn't doing anything anyway:

```
/etc/init.d/dnsmasq stop
/etc/init.d/dnsmasq disable
/etc/init.d/adguardhome enable
/etc/init.d/adguardhome start
```

**2. Run the setup wizard** at `http://192.168.1.1:3000`:
- Admin web interface: all interfaces, port **8080** (LuCI already uses 80)
- DNS server: all interfaces, port **53**

**3. Set upstream DNS** under Settings > DNS settings, for example `https://dns.quad9.net/dns-query`.

**4. Point the network at it.** On the main router, set the DHCP server to hand out the 854-v6's IP as the DNS server. Devices pick it up when they renew their lease.

If the 854-v6 goes down, so does DNS for everything. The fix is to point the main router's DHCP back at itself or a public resolver.

## Mosquitto (MQTT)

An MQTT broker for Home Assistant, rtl_433 and anything else that speaks MQTT.

```
cat > /etc/mosquitto/mosquitto.conf <<'EOF'
listener 1883
allow_anonymous false
password_file /etc/mosquitto/passwd
EOF
mosquitto_passwd -c /etc/mosquitto/passwd ha
chown mosquitto:mosquitto /etc/mosquitto/passwd
chmod 0600 /etc/mosquitto/passwd
/etc/init.d/mosquitto enable
/etc/init.d/mosquitto restart
```

`mosquitto_passwd` asks for the password. Add more users the same way, without `-c` (which overwrites the file).

In Home Assistant: Settings > Devices & services > Add integration > MQTT, broker `192.168.1.1`, port 1883, user `ha`.

## Syslog collector

rsyslog listens on UDP 514 and writes everything it receives to `/srv/logs/remote.log`. It only collects logs from other devices. The router's own log is still in LuCI and `logread`.

Point other devices at it. On MikroTik RouterOS:

```
/system logging action add name=adtran target=remote remote=192.168.1.1 remote-port=514
/system logging add topics=info action=adtran
/system logging add topics=warning action=adtran
/system logging add topics=error action=adtran
/system logging add topics=critical action=adtran
```

Read it with `tail -f /srv/logs/remote.log`. Failed logins show up with `grep -i 'login failure' /srv/logs/remote.log`.

The file has no rotation. Router logs are small, so it takes a long time to matter. Check it with `du -h /srv/logs` now and then.

## rtl_433 (433 MHz sensors)

Needs an RTL-SDR USB stick (RTL2832U based, like the RTL-SDR Blog V3 or V4). It decodes cheap wireless sensors (weather stations, freezer thermometers, soil and water temperature probes) and publishes them to MQTT. Set up Mosquitto first.

Plug the stick in, then test it. This prints every sensor it hears; give it a few minutes and stop it with Ctrl+C:

```
rtl_433
```

Then run it as a service, publishing to the local broker. Use the MQTT password you set for `ha`, or make a separate MQTT user for rtl_433:

```
uci set rtl_433.rtl_433.enabled='1'
uci -q delete rtl_433.rtl_433.env
uci add_list rtl_433.rtl_433.env='MQTT_USERNAME=ha'
uci add_list rtl_433.rtl_433.env='MQTT_PASSWORD=your-mqtt-password'
uci add_list rtl_433.rtl_433.env='TZ=America/Moncton'
uci -q delete rtl_433.rtl_433.flags
uci add_list rtl_433.rtl_433.flags='-Fmqtt://127.0.0.1:1883,retain=1'
uci add_list rtl_433.rtl_433.flags='-Csi'
uci commit rtl_433
/etc/init.d/rtl_433 enable
/etc/init.d/rtl_433 restart
```

Readings land under the `rtl_433/` topic. To have them show up as Home Assistant entities, install the "rtl_433 MQTT Auto Discovery" add-on in Home Assistant and point it at this broker.

The stick does one job at a time. Using it for anything else means stopping rtl_433 first.

## ser2net (network Zigbee stick)

Lets Home Assistant use a Zigbee USB stick plugged into this router instead of the Pi. Drivers are included for the common stick chips (CP210x, CH341/CH9102, FTDI, PL2303, CDC-ACM).

Plug the stick in and find its device:

```
ls /dev/ttyUSB* /dev/ttyACM* 2>/dev/null
```

Share it on TCP port 6638 (swap in `/dev/ttyACM0` if that's what showed up):

```
uci set ser2net.global.enabled='1'
uci set ser2net.zigbee='proxy'
uci set ser2net.zigbee.enabled='1'
uci set ser2net.zigbee.port='6638'
uci set ser2net.zigbee.protocol='raw'
uci set ser2net.zigbee.device='/dev/ttyUSB0'
uci set ser2net.zigbee.baudrate='115200'
uci set ser2net.zigbee.databits='8'
uci set ser2net.zigbee.parity='none'
uci set ser2net.zigbee.stopbits='1'
uci set ser2net.zigbee.local='1'
uci commit ser2net
/etc/init.d/ser2net enable
/etc/init.d/ser2net restart
```

In Home Assistant:
- **ZHA:** when it asks for the serial port, pick manual entry and use `socket://192.168.1.1:6638`.
- **Zigbee2MQTT:** set the serial port to `tcp://192.168.1.1:6638`.

Keep this on a wired connection. Zigbee over the network doesn't tolerate dropouts well.

## Printer server (p910nd)

Shares a USB printer on TCP port 9100. Plug the printer in and check it showed up with `ls /dev/usb/lp0`. Then:

```
uci set p910nd.@p910nd[0].enabled='1'
uci commit p910nd
/etc/init.d/p910nd enable
/etc/init.d/p910nd restart
```

On a Mac: System Settings > Printers & Scanners > Add Printer > the IP tab. Address `192.168.1.1`, protocol **HP Jetdirect - Socket**, then pick the printer's driver under Use. On Windows, add a printer with a Standard TCP/IP port at the same address.

This works with any printer that has a driver on your computer, since the router only passes the data through.

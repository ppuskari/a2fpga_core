#!/usr/bin/env bash
# M10 A1 ECM-only gadget; does not alter boot config, Wi-Fi, default route or other gadgets.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run with sudo"; exit 1; }
modprobe libcomposite
mountpoint -q /sys/kernel/config || mount -t configfs none /sys/kernel/config
root=/sys/kernel/config/usb_gadget
g="$root/a2fpga_m10"
if [[ ${1:-up} == down ]]; then
    if [[ -d "$g" ]]; then
        printf '\n' > "$g/UDC"
        rm -f "$g/configs/c.1/ecm.usb0"
        rmdir "$g/functions/ecm.usb0" "$g/configs/c.1/strings/0x409" "$g/configs/c.1" "$g/strings/0x409" "$g"
    fi
    exit 0
fi
[[ ${1:-up} == up ]] || { echo "Usage: $0 up|down"; exit 2; }
if [[ -d "$g" ]]; then
    echo "Our gadget already exists; run $0 down before recreating"; exit 1
fi
if [[ -d /sys/module/g_ether ]]; then
    echo "g_ether already loaded; disable legacy gadget before using ECM-only script"; exit 1
fi
for f in "$root"/*/UDC; do
    [[ -e "$f" ]] || continue
    [[ -z "$(cat "$f")" ]] || { echo "Another gadget already owns the UDC: $f"; exit 1; }
done
mapfile -t udcs < <(ls /sys/class/udc)
[[ ${#udcs[@]} -eq 1 ]] || { echo "Expected one UDC; check dtoverlay=dwc2,dr_mode=peripheral and reboot"; exit 1; }
mkdir "$g"
# Linux Foundation composite gadget IDs: local experiment only, not a product VID/PID.
echo 0x1d6b > "$g/idVendor"
echo 0x0104 > "$g/idProduct"
echo 0x0200 > "$g/bcdUSB"
echo 0x0100 > "$g/bcdDevice"
mkdir "$g/strings/0x409"
echo A2FPGA-M10-A1 > "$g/strings/0x409/serialnumber"
echo A2FPGA-Lab > "$g/strings/0x409/manufacturer"
echo "M10 ECM link" > "$g/strings/0x409/product"
mkdir "$g/configs/c.1"
mkdir "$g/configs/c.1/strings/0x409"
echo ECM > "$g/configs/c.1/strings/0x409/configuration"
# Bus-powered descriptor: use an adequately powered USB hub; no second unisolated supply.
echo 0x80 > "$g/configs/c.1/bmAttributes"
echo 500 > "$g/configs/c.1/MaxPower"
mkdir "$g/functions/ecm.usb0"
echo 02:41:32:10:00:01 > "$g/functions/ecm.usb0/dev_addr"
echo 02:41:32:10:00:02 > "$g/functions/ecm.usb0/host_addr"
ln -s "$g/functions/ecm.usb0" "$g/configs/c.1/"
echo "${udcs[0]}" > "$g/UDC"
iface=$(cat "$g/functions/ecm.usb0/ifname")
ip link set dev "$iface" up
ip address replace 192.168.77.1/24 dev "$iface"
echo "M10 ECM: $iface 192.168.77.1/24; BL616 192.168.77.2"
ip -br addr show dev "$iface"

port=${1:-}
if [ -z "$port" ]; then
  for candidate in /dev/serial/by-id/usb-Espressif_USB_JTAG_serial_debug_unit_*-if00; do
    [ -e "$candidate" ] && port=$candidate && break
  done
fi
[ -n "$port" ] || { echo "esp-waker-flash: no ESP32-S3 found; pass the serial port" >&2; exit 1; }

if [ -z "${SOPS_AGE_KEY:-}" ]; then
  SOPS_AGE_KEY=$(sudo ssh-to-age -private-key -i /etc/ssh/ssh_host_ed25519_key)
  export SOPS_AGE_KEY
fi

work=$(umask 077 && mktemp -d)
trap 'rm -rf "$work"' EXIT

psk=$(sops -d --extract '["wifi-psk"]' @secrets@)
tskey=$(sops -d --extract '["esp-waker-tailscale-key"]' @secrets@)
{
  echo "key,type,encoding,value"
  echo "waker,namespace,,"
  echo "ssid,data,string,@ssid@"
  echo "psk,data,string,$psk"
  echo "tskey,data,string,$tskey"
} > "$work/waker.csv"
unset psk tskey

@idf@/python-env/bin/python3 @idf@/components/nvs_flash/nvs_partition_generator/nvs_partition_gen.py \
  generate "$work/waker.csv" "$work/waker.bin" 0x6000 >/dev/null

cd @firmware@
# shellcheck disable=SC2046
@idf@/python-env/bin/python3 -m esptool --chip esp32s3 --port "$port" --before default_reset --after hard_reset \
  write_flash $(cat flash_args) 0x1F0000 "$work/waker.bin"

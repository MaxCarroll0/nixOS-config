mode=update
host=
port=
after=hard_reset
while [ $# -gt 0 ]; do
  case $1 in
    --first) mode=first ;;
    --lockdown) mode=lockdown ;;
    --ota) mode=ota ;;
    --host) host=$2; shift ;;
    --port) port=$2; shift ;;
    *) echo "usage: esp-waker-flash [--ota|--first|--lockdown] [--host HOST] [--port PORT]" >&2; exit 2 ;;
  esac
  shift
done

if [ -z "${SOPS_AGE_KEY:-}" ]; then
  SOPS_AGE_KEY=$(sudo ssh-to-age -private-key -i /etc/ssh/ssh_host_ed25519_key)
  export SOPS_AGE_KEY
fi
[ -n "$SOPS_AGE_KEY" ] || { echo "esp-waker-flash: no sops age key" >&2; exit 1; }

py=@idf@/python-env/bin/python3
work=$(umask 077 && mktemp -d -p /dev/shm esp-waker.XXXXXX)
trap 'rm -rf "$work"' EXIT
keys=$work/keys
out=$work/bundle
mkdir -m 700 "$keys" "$out"

secret() { sops -d --extract "[\"$1\"]" @secrets@; }
sign() { $py -m espsecure sign_data --version 2 --keyfile "$keys/signing.pem" --output "$2" "$1" >/dev/null; }
secret esp-waker-signing-key > "$keys/signing.pem"

if [ "$mode" = ota ]; then
  sign @firmware@/esp_waker.bin "$keys/app.bin"
  build=$(od -An -tx1 -j176 -N4 @firmware@/esp_waker.bin | tr -d ' \n')
  curl --fail-with-body -sS -m 300 -H 'Expect:' -H 'Content-Type: application/octet-stream' \
    --data-binary "@$keys/app.bin" "http://@espIp@/ota"
  running=
  for _ in $(seq 60); do
    sleep 5
    running=$(curl -s -m 4 "http://@espIp@/health" | jq -r .build 2>/dev/null) || continue
    case $running in
      "$build"*) echo "esp-waker-flash: running build $build"; exit 0 ;;
    esac
  done
  echo "esp-waker-flash: build $build did not come up; it runs ${running:-nothing reachable}" >&2
  exit 1
fi

secret esp-waker-flash-key | base64 -d > "$keys/flash.key"
secret esp-waker-nvs-keys | base64 -d > "$keys/nvs_keys.bin"
[ "$(stat -c %s "$keys/flash.key")" = 64 ] || { echo "esp-waker-flash: flash key is not 64 bytes" >&2; exit 1; }

psk=$(secret wifi-psk)
tskey=$(secret esp-waker-tailscale-key)
{
  echo "key,type,encoding,value"
  echo "waker,namespace,,"
  echo "ssid,data,string,@ssid@"
  echo "psk,data,string,$psk"
  echo "tskey,data,string,$tskey"
} > "$keys/waker.csv"
unset psk tskey
$py @idf@/components/nvs_flash/nvs_partition_generator/nvs_partition_gen.py \
  encrypt "$keys/waker.csv" "$out/waker.bin" 0x6000 --inputkey "$keys/nvs_keys.bin" --outdir "$keys" >/dev/null

encrypt() { $py -m espsecure encrypt_flash_data --aes_xts --keyfile "$keys/flash.key" --address "$1" --output "$3" "$2" >/dev/null; }

sign @firmware@/bootloader/bootloader.bin "$keys/bootloader.bin"
sign @firmware@/esp_waker.bin "$keys/app.bin"
[ "$(stat -c %s "$keys/bootloader.bin")" -le $((0x10000)) ] || { echo "esp-waker-flash: bootloader overlaps the partition table" >&2; exit 1; }
encrypt 0x0 "$keys/bootloader.bin" "$out/bootloader.bin"
encrypt 0x10000 @firmware@/partition_table/partition-table.bin "$out/partitions.bin"
encrypt 0x17000 "$keys/nvs_keys.bin" "$out/nvs_keys.bin"
encrypt 0x20000 "$keys/app.bin" "$out/app.bin"
head -c $((0x6000)) /dev/zero | tr '\0' '\377' > "$out/blank.bin"
head -c $((0x2000)) "$out/blank.bin" > "$keys/otadata.bin"
encrypt 0x206000 "$keys/otadata.bin" "$out/otadata.bin"

images="0x0 bootloader.bin 0x10000 partitions.bin 0x17000 nvs_keys.bin 0x20000 app.bin 0x200000 waker.bin 0x206000 otadata.bin"
[ "$mode" = update ] || images="$images 0x11000 blank.bin"

if [ "$mode" = lockdown ]; then
  cp "$keys/flash.key" "$out/flash.key"
  $py -m espsecure extract_public_key --version 2 --keyfile "$keys/signing.pem" "$out/signing_pub.pem" >/dev/null
  after=no_reset
  cat >&2 <<EOF
esp-waker-flash --lockdown burns, irreversibly:
  BLOCK_KEY0+1   XTS_AES_256_KEY (from sops esp-waker-flash-key), read and write protected
  BLOCK_KEY2     SECURE_BOOT_DIGEST0 (from sops esp-waker-signing-key)
  then flashes the signed, encrypted images, then:
  SPI_BOOT_CRYPT_CNT=7 SECURE_BOOT_EN SECURE_BOOT_KEY_REVOKE1 SECURE_BOOT_KEY_REVOKE2
  DIS_DOWNLOAD_MANUAL_ENCRYPT DIS_DOWNLOAD_ICACHE DIS_DOWNLOAD_DCACHE DIS_DIRECT_BOOT
  DIS_USB_JTAG DIS_PAD_JTAG, write-protect RD_DIS, and last ENABLE_SECURITY_DOWNLOAD
The device then boots only images signed with the sops key and is flashable only with them.
EOF
  printf 'type "lock esp-waker" to continue: ' >&2
  read -r answer < /dev/tty
  [ "$answer" = "lock esp-waker" ] || { echo "esp-waker-flash: aborted" >&2; exit 1; }
fi

cat > "$out/run.sh" <<'EOF'
set -eu
cd "$(dirname "$0")"
mode=$1 after=$2 port=$3 images=$4
if [ -z "$port" ]; then
  for candidate in /dev/serial/by-id/usb-Espressif_USB_JTAG_serial_debug_unit_*-if00; do
    [ -e "$candidate" ] && port=$candidate && break
  done
fi
[ -n "$port" ] || { echo "esp-waker-flash: no ESP32-S3 found; pass --port" >&2; exit 1; }
efuse() { $ESPEFUSE --chip esp32s3 --port "$port" --before default_reset --do-not-confirm "$@"; }
if [ "$mode" = lockdown ]; then
  efuse summary --format json --file state.json
  $JQ -e '(.SPI_BOOT_CRYPT_CNT.value | . == 0 or . == "Disable") and (.SECURE_BOOT_EN.value | not)' state.json >/dev/null ||
    { echo "esp-waker-flash: security eFuses already set; refusing" >&2; exit 1; }
  if $JQ -e '.KEY_PURPOSE_0.value == "XTS_AES_256_KEY_1" and .KEY_PURPOSE_1.value == "XTS_AES_256_KEY_2"' state.json >/dev/null; then
    echo "esp-waker-flash: flash encryption key already burned"
  else
    efuse burn_key BLOCK_KEY0 flash.key XTS_AES_256_KEY
  fi
  efuse burn_key_digest BLOCK_KEY2 signing_pub.pem SECURE_BOOT_DIGEST0
fi
$ESPTOOL --chip esp32s3 --port "$port" --before default_reset --after "$after" --no-stub \
  write_flash --force --flash_mode keep --flash_freq keep --flash_size 4MB $images
if [ "$mode" = lockdown ]; then
  efuse burn_efuse SPI_BOOT_CRYPT_CNT 7 SECURE_BOOT_EN 1 SECURE_BOOT_KEY_REVOKE1 1 SECURE_BOOT_KEY_REVOKE2 1 \
    DIS_DOWNLOAD_MANUAL_ENCRYPT 1 DIS_DOWNLOAD_ICACHE 1 DIS_DOWNLOAD_DCACHE 1 DIS_DIRECT_BOOT 1 \
    DIS_USB_JTAG 1 DIS_PAD_JTAG 1
  efuse write_protect_efuse RD_DIS
  efuse burn_efuse ENABLE_SECURITY_DOWNLOAD 1
  $ESPTOOL --chip esp32s3 --port "$port" --no-stub --after hard_reset get_security_info
fi
EOF

if [ -z "$host" ]; then
  ESPTOOL="$py -m esptool" ESPEFUSE="$py -m espefuse" JQ=jq sh "$out/run.sh" "$mode" "$after" "$port" "$images"
else
  rdir=$(ssh "$host" 'umask 077 && mktemp -d -p /dev/shm esp-waker.XXXXXX')
  tar -C "$out" -cf - . | ssh "$host" "tar -C $rdir -xf -"
  ssh -A "$host" "bin=\$(nix-shell -p esptool jq --run 'dirname \$(command -v esptool) && dirname \$(command -v jq)' | tr '\n' ' ');
    set -- \$bin; sudo env ESPTOOL=\$1/esptool ESPEFUSE=\$1/espefuse JQ=\$2/jq sh $rdir/run.sh $mode $after '$port' '$images';
    s=\$?; sudo rm -rf $rdir; exit \$s"
fi

swap=/var/lib/hibernate-room/swapfile
reserve_kib=$((2 * 1024 * 1024))

meminfo() { awk -v k="$1:" '$1 == k { print $2 }' /proc/meminfo; }

anon_kib=$(($(meminfo 'Active(anon)') + $(meminfo 'Inactive(anon)') + $(meminfo Shmem) + 512 * 1024))
mkdir -p "$(dirname "$swap")"
chmod 700 "$(dirname "$swap")"
if swapon --show=NAME --noheadings | grep -qxF "$swap"; then
  swapoff "$swap"
fi
rm -f "$swap"
avail_kib=$(df --output=avail -k "$(dirname "$swap")" | tail -n 1)
size_kib=$((anon_kib < avail_kib - reserve_kib ? anon_kib : avail_kib - reserve_kib))
size_mib=$((size_kib / 1024))

if [ "$size_mib" -lt 1024 ]; then
  echo "only $((avail_kib >> 10)) MiB free on disk; hibernating on the standing swap alone" >&2
else
  fallocate -l "${size_mib}M" "$swap"
  chmod 600 "$swap"
  mkswap "$swap" >/dev/null
  swapon --priority 32767 "$swap"
  echo "temporary swap $size_mib MiB for $((anon_kib >> 10)) MiB of anonymous memory"
fi

if ! systemctl hibernate; then
  echo "hibernate refused; releasing the temporary swap" >&2
  systemctl start hibernate-room-release.service
  exit 1
fi

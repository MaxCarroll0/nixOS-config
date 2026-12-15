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
  echo 0 >/sys/power/resume_offset
  echo 0:0 >/sys/power/resume
else
  fallocate -l "${size_mib}M" "$swap"
  chmod 600 "$swap"
  mkswap "$swap" >/dev/null
  swapon --priority 0 "$swap"
  offset=$(filefrag -v "$swap" | awk '$1 == "0:" { sub(/\.\./, "", $4); print $4 }')
  echo "$offset" >/sys/power/resume_offset
  stat -c '%Hd:%Ld' "$swap" >/sys/power/resume
  echo "temporary swap $size_mib MiB at offset $offset for $((anon_kib >> 10)) MiB of anonymous memory"
fi

reason=${1:-requested}
systemd-run --quiet --collect --machine=max@ --user "$(command -v notify-send)" -u critical -a hibernate \
  "Hibernating: $reason" "Saving $((anon_kib >> 10)) MiB, about $((anon_kib / 1024 / 100)) s; the screen stays frozen until power off" || true
sleep 1

if ! systemctl hibernate; then
  echo "hibernate refused; releasing the temporary swap" >&2
  systemctl start hibernate-room-release.service
  exit 1
fi

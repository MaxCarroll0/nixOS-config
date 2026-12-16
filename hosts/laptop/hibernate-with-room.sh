swap=/var/lib/hibernate-room/swapfile
run=/run/hibernate-room
console=63
reserve_kib=$((2 * 1024 * 1024))

meminfo() { awk -v k="$1:" '$1 == k { print $2 }' /proc/meminfo; }
used_kib() { echo $(($(meminfo MemTotal) - $(meminfo MemFree))); }

reason=${1:-requested}
mkdir -p "$run"
tty=/dev/tty$console
read -r level _ </proc/sys/kernel/printk
echo "$level" >"$run/printk"
active=$(cat /sys/class/tty/tty0/active)
echo "${active#tty}" >"$run/vt"
trap 'systemctl start hibernate-room-release.service' ERR
timeout 5 chvt "$console" || echo "console switch to tty$console timed out" >&2
say() { printf '%s\n' "$*" >"$tty"; }
printf '\033[2J\033[H\033[?25l' >"$tty"
say "Hibernating: $reason"
say ""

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
  say "Only $((avail_kib >> 10)) MiB free on disk; using the standing swap alone."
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
  say "Swap ready: $size_mib MiB."
fi

systemctl start hibernate-fit.service
image_kib=$(($(cat /sys/power/image_size) >> 10))
start_kib=$(used_kib)
goal=$((start_kib - image_kib))
began=$SECONDS
stalls=0
while [ "$goal" -gt 0 ]; do
  used=$(used_kib)
  freed=$((start_kib - used))
  [ "$freed" -lt "$goal" ] || break
  spent=$((SECONDS - began))
  filled=$((freed * 30 / goal))
  bar=$(printf '%*s' "$filled" '' | tr ' ' '#')$(printf '%*s' $((30 - filled)) '' | tr ' ' '.')
  left="estimating"
  [ "$spent" -lt 2 ] || [ "$freed" -le 0 ] || left="$(((goal - freed) * spent / freed)) s left"
  printf '\rFreeing memory [%s] %d of %d MiB, %s    ' "$bar" $((freed >> 10)) $((goal >> 10)) "$left" >"$tty"
  echo 256M >/sys/fs/cgroup/memory.reclaim 2>/dev/null || true
  if [ "$(used_kib)" -lt $((used - 32768)) ]; then stalls=0; else stalls=$((stalls + 1)); fi
  [ "$stalls" -lt 4 ] || break
done
freed=$((start_kib - $(used_kib)))
echo "freed $((freed >> 10)) of $((goal > 0 ? goal >> 10 : 0)) MiB in $((SECONDS - began)) s toward a $((image_kib >> 10)) MiB image"
say ""
say "Freed $((freed >> 10)) MiB in $((SECONDS - began)) s. Writing a $((image_kib >> 10)) MiB image; the machine powers off when done."
say ""

echo 7 >/proc/sys/kernel/printk
trap - ERR
if ! systemctl hibernate; then
  echo "hibernate refused; releasing the temporary swap" >&2
  systemctl start hibernate-room-release.service
  exit 1
fi

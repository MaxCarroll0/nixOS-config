pulse_edges=10
min_ms=120
max_ms=300
hold_s=2
safe_cmdline=/boot/firmware/safe/cmdline.txt

to_ms() {
  local fraction=${1#*.}000
  echo $((${1%.*} * 1000 + 10#${fraction:0:3}))
}

requested() {
  local edges=0 last=0 edge stamp now width status
  while true; do
    if [ "$edges" -ge "$pulse_edges" ] && [ "$edge" = 1 ]; then
      status=0
      read -r -t "$hold_s" edge stamp || status=$?
      [ "$status" -gt 128 ] && return 0
      [ "$status" = 0 ] || return 1
    else
      read -r edge stamp || return 1
    fi
    now=$(to_ms "$stamp")
    width=$((now - last))
    last=$now
    if [ "$width" -ge "$min_ms" ] && [ "$width" -le "$max_ms" ]; then
      edges=$((edges + 1))
    else
      edges=0
    fi
  done
}

while requested; do
  echo "ESP requested a safe reboot"
  [ -f "$safe_cmdline" ] || continue
  systemctl reboot --no-block
  sleep 90
  systemctl reboot --force --force
done < <(stdbuf -oL gpiomon -b pull-down -e both -F '%e %S' GPIO22)
exit 1

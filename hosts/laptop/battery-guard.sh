threshold=10
window=180
state=/run/battery-guard
mkdir -p "$state"

bat=$(echo /sys/class/power_supply/BAT*)
[ -d "$bat" ] || exit 0
capacity=$(cat "$bat/capacity")
status=$(cat "$bat/status")
charge=$(cat "$bat/energy_now" 2>/dev/null || cat "$bat/charge_now")
now=$(date +%s)

if [ -f "$state/attempt" ] && [ $((now - $(cat "$state/attempt"))) -lt 120 ]; then
  exit 0
fi

touch "$state/history"
awk -v cutoff=$((now - 2 * window)) '$1 >= cutoff' "$state/history" >"$state/history.new"
echo "$now $charge" >>"$state/history.new"
mv "$state/history.new" "$state/history"

[ "$capacity" -le "$threshold" ] || exit 0

falling=no
if [ "$status" = Discharging ]; then
  falling=yes
else
  read -r at before < <(awk -v cutoff=$((now - window)) '$1 <= cutoff' "$state/history" | tail -n 1) || true
  if [ -n "${at:-}" ] && [ "$charge" -lt "$before" ]; then
    falling=yes
  fi
fi

[ "$falling" = yes ] || exit 0

echo "battery $capacity% and $status but falling; hibernating"
rm -f "$state/history"
echo "$now" >"$state/attempt"
exec hibernate-with-room "battery $capacity%"

state=/run/power-source
dropins=/run/systemd/system
mkdir -p "$state"
read -ra stop <<<"$BATTERY_STOP"

source=battery
for supply in /sys/class/power_supply/*; do
  [ "$(cat "$supply/type" 2>/dev/null)" = Mains ] || continue
  if [ "$(cat "$supply/online" 2>/dev/null)" = 1 ]; then
    source=ac
  fi
done

if [ "$(cat "$state/source" 2>/dev/null)" = "$source" ]; then
  exit 0
fi

if [ "$source" = battery ]; then
  mkdir -p "$dropins/vmagent.service.d"
  printf '[Service]\nEnvironment=remoteWrite_flushInterval=%s\n' "$BATTERY_FLUSH" \
    >"$dropins/vmagent.service.d/power-source.conf"
  for timer in $BATTERY_TIMERS; do
    mkdir -p "$dropins/$timer.timer.d"
    printf '[Timer]\nOnUnitActiveSec=\nOnUnitActiveSec=%s\n' "$BATTERY_INTERVAL" \
      >"$dropins/$timer.timer.d/power-source.conf"
  done
else
  rm -f "$dropins/vmagent.service.d/power-source.conf"
  for timer in $BATTERY_TIMERS; do
    rm -f "$dropins/$timer.timer.d/power-source.conf"
  done
fi

systemctl daemon-reload
if [ "$source" = battery ]; then
  systemctl stop "${stop[@]}"
else
  systemctl start "${stop[@]}"
  for unit in $AC_DEFERRED; do
    if [ "$(systemctl show -p ConditionResult --value "$unit")" = no ]; then
      systemctl start --no-block "$unit"
    fi
  done
fi
systemctl try-restart vmagent.service
for timer in $BATTERY_TIMERS; do
  systemctl try-restart "$timer.timer"
done

echo "$source" >"$state/source"
echo "power source: $source"

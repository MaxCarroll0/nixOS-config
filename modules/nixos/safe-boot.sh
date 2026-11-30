booted=$(readlink -f /run/booted-system)
fw=/boot/firmware
if [ "$(readlink -f /nix/var/nix/profiles/safe-system || true)" = "$booted" ] && grep -q -F "init=$booted/init" "$fw/safe/cmdline.txt" 2>/dev/null; then
  exit 0
fi
if ! tailscale status --json | jq -e '.BackendState == "Running" and .Self.Online' >/dev/null; then
  echo "tailnet not up; not marking $booted"
  exit 0
fi
src=
for d in "$fw"/nixos/default "$fw"/nixos/*-default; do
  init=$(grep -o 'init=[^ ]*' "$d/cmdline.txt" 2>/dev/null | cut -d= -f2 || true)
  if [ -n "$init" ] && [ "$(readlink -f "$(dirname "$init")")" = "$booted" ]; then
    src=$d
    break
  fi
done
if [ -z "$src" ]; then
  echo "no generation dir boots $booted"
  exit 0
fi
nix-env -p /nix/var/nix/profiles/safe-system --set "$booted"
nix-env -p /nix/var/nix/profiles/safe-system --delete-generations old
rm -rf "$fw/safe.new" "$fw/safe.old"
cp -r "$src" "$fw/safe.new"
sed -i "s|init=[^ ]*|init=$booted/init|" "$fw/safe.new/cmdline.txt"
sync
if [ -d "$fw/safe" ]; then mv "$fw/safe" "$fw/safe.old"; fi
mv "$fw/safe.new" "$fw/safe"
sync
rm -rf "$fw/safe.old"
echo "safe boot is $booted from $src"

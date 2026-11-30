booted=$(readlink -f /run/booted-system)
fw=/boot/firmware
if [ "$(readlink -f /nix/var/nix/profiles/safe-system || true)" = "$booted" ] && [ -f "$fw/safe/cmdline.txt" ]; then
  exit 0
fi
if ! tailscale status --json | jq -e '.BackendState == "Running" and .Self.Online' >/dev/null; then
  echo "tailnet not up; not marking $booted"
  exit 0
fi
src=$(grep -l -F "init=$booted/init" "$fw"/nixos/*/cmdline.txt | head -n1 || true)
if [ -z "$src" ]; then
  echo "no generation dir boots $booted"
  exit 0
fi
rm -rf "$fw/safe.new" "$fw/safe.old"
cp -r "$(dirname "$src")" "$fw/safe.new"
sync
if [ -d "$fw/safe" ]; then mv "$fw/safe" "$fw/safe.old"; fi
mv "$fw/safe.new" "$fw/safe"
sync
rm -rf "$fw/safe.old"
nix-env -p /nix/var/nix/profiles/safe-system --set "$booted"
nix-env -p /nix/var/nix/profiles/safe-system --delete-generations old
echo "safe boot is $booted"

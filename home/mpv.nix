# mpv settings and scripts.
{ pkgs, ... }:
let
  await-default-sink-change = pkgs.writeShellApplication {
    name = "await-default-sink-change";
    runtimeInputs = [
      pkgs.pipewire
      pkgs.util-linux
      pkgs.gnused
    ];
    text = ''
      known=''${1:-}
      exec {updates}< <(exec setpriv --pdeathsig TERM pw-metadata -m -n default 0 default.audio.sink)
      while read -r -u "$updates" line; do
        sink=$(sed -n "s/^update:.*\"name\":\"\([^\"]*\)\".*/\1/p" <<< "$line")
        if [[ -n $sink && $sink != "$known" ]]; then
          printf '%s' "$sink"
          exit 0
        fi
      done
      exit 1
    '';
  };
in
{
  xdg.configFile."mpv/mpv.conf" = {
    force = true;
    text = ''
      fullscreen=yes
      screenshot-format=png
      screenshot-png-compression=7
    '';
  };

  xdg.configFile."mpv/scripts/pause-on-sink-change.lua".source =
    pkgs.replaceVars ./mpv/pause-on-sink-change.lua
      {
        awaitDefaultSinkChange = "${await-default-sink-change}/bin/await-default-sink-change";
      };
}

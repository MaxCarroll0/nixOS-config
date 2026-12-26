# Commands that tell whether a build here would wait for a remote builder.

{
  config,
  pkgs,
  lib,
}:

let
  client = config.local.build.client or { enable = false; };
  builders = if client.enable then lib.attrValues client.builders else [ ];
  remoteOnly = if client.enable then client.remoteOnly else [ ];

  probes = lib.concatMapStringsSep " || " (
    b:
    "${config.local.peerTransport.package}/bin/peer-connect ${lib.escapeShellArg b.peer} ${toString b.port} --probe >/dev/null 2>&1"
  ) builders;

  waitsFilter = pkgs.writeText "builder-waits.jq" ''
    def flag($name): .value.env[$name] // .value.structuredAttrs[$name];
    def features: flag("requiredSystemFeatures") // [] | if type == "string" then split(" ") else . end;
    def packageName: .value.name | sub("-[0-9].*$"; "");
    .derivations | to_entries[]
    | select(flag("preferLocalBuild") | . != true and . != "1")
    | select(.value.system | IN($systems[]))
    | select((features | index("big-parallel")) or (packageName | IN($packages[])))
    | .value.name
  '';
in
{
  answers = pkgs.writeShellApplication {
    name = "builder-answers";
    text = ''
      answers() { ${if builders == [ ] then "true" else probes}; }
      answers && exit 0
      [ "''${1:-}" = --wake ] || exit 1
      command -v wake-peer >/dev/null || exit 1
      ${lib.concatMapStringsSep "\n" (b: "wake-peer ${lib.escapeShellArg b.wakePeer} || true") builders}
      for _ in {1..15}; do
        answers && exit 0
        sleep 2
      done
      exit 1
    '';
  };

  waits = pkgs.writeShellApplication {
    name = "builder-waits";
    runtimeInputs = [
      config.nix.package
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.jq
    ];
    text = ''
      packages=${lib.escapeShellArg (builtins.toJSON remoteOnly)}
      [ "''${1:-}" = --big-parallel ] && packages='[]'
      mapfile -t drvs < <(grep -oE '/nix/store/[a-z0-9]{32}-[^/" ]*\.drv' | sort -u)
      [ "''${#drvs[@]}" -gt 0 ] || exit 0
      nix derivation show "''${drvs[@]}" \
        | jq -r --argjson packages "$packages" \
          --argjson systems ${lib.escapeShellArg (builtins.toJSON (lib.concatMap (b: b.systems) builders))} \
          -f ${waitsFilter}
    '';
  };
}

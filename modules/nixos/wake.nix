# Wake a peer over Wake-on-LAN and unlock its encrypted root from initrd.

{
  config,
  pkgs,
  lib,
  ...
}:

let
  cfg = config.local.wake;

  peerCase = name: p: /* bash */ ''
    ${name})
      mac="${toString (p.mac or "")}"
      wakers="${toString p.wakers}"
      bcast="${toString (p.broadcast or "")}"
      unlockPort="${toString p.unlockPort}"
      passFile="${toString (if p.passphraseFile == null then "" else p.passphraseFile)}"
      timeout="${toString p.timeoutSeconds}"
      lanHost="${toString (if p.address == null then "" else p.address)}"
      guestOf="${toString (if p.guestOf == null then "" else p.guestOf)}"
      guestPort="${toString p.guestPort}"
      ;;
  '';

  wakePeer = pkgs.writeShellApplication {
    name = "wake-peer";
    runtimeInputs = with pkgs; [
      netcat-openbsd
      iputils
      wol
      curl
      openssh
      coreutils
      gnugrep
      iproute2
      jq
      tailscale
    ];
    text =
      builtins.replaceStrings
        [ "@peers@" "@relays@" ]
        [
          (lib.concatStrings (lib.mapAttrsToList peerCase cfg.peers))
          (lib.escapeShellArgs (lib.mapAttrsToList (name: address: "${name}=${address}") cfg.relays))
        ]
        (builtins.readFile ./wake-peer.sh);
  };
in

{
  imports = [ ./fleet-power.nix ];

  options.local.wake = {
    peers = lib.mkOption {
      default = { };
      description = "Hosts this machine may wake and unlock.";
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            mac = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            broadcast = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Optional extra broadcast address; local ones are derived at runtime.";
            };

            address = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Optional LAN address; only needed for the initrd unlock probe.";
            };
            wakers = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Addresses of waker devices asked over HTTP to wake this peer before any magic packet.";
            };
            unlockPort = lib.mkOption {
              type = lib.types.port;
              default = 2222;
            };
            passphraseFile = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Set only when this host performs the unlock itself.";
            };
            timeoutSeconds = lib.mkOption {
              type = lib.types.int;
              default = 90;
            };
            guestOf = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Host whose wake endpoint starts this guest VM after the host itself is woken; default none.";
            };
            guestPort = lib.mkOption {
              type = lib.types.port;
              default = 9099;
              description = "Port of the host's wake endpoint that starts the guest; default 9099.";
            };
          };
        }
      );
    };

    relays = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      description = "Hosts that may be asked to send the magic packet on this host's behalf.";
    };

    package = lib.mkOption {
      type = lib.types.package;
      default = wakePeer;
      readOnly = true;
    };
  };

  config = lib.mkIf (cfg.peers != { }) {
    environment.systemPackages = [ wakePeer ];
  };
}

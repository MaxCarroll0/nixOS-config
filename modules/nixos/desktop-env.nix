# Graphical session: Hyprland, optional Plasma, audio, printing, Chromium.

{
  config,
  lib,
  pkgs,
  pkgs-unstable,
  inputs,
  ...
}:

let
  askpass = lib.getExe pkgs.kdePackages.ksshaskpass;
  sshAdd = lib.getExe' pkgs.openssh "ssh-add";
  sshAgent = lib.getExe' pkgs.openssh "ssh-agent";
  plasma = config.local.desktop.plasma.enable;

  # uwsm otherwise waits up to 60s for graphical.target, which sits behind the VPN bootstrap.
  hyprlandSession =
    (pkgs.writeTextDir "share/wayland-sessions/hyprland-nowait.desktop" ''
      [Desktop Entry]
      Name=Hyprland
      Comment=Hyprland under uwsm, started without waiting for graphical.target
      Exec=uwsm start -g -1 -e -D Hyprland hyprland.desktop
      Type=Application
      DesktopNames=Hyprland
    '').overrideAttrs
      { passthru.providedSessions = [ "hyprland-nowait" ]; };

  # KDE askpass keeps sudo passwords out of the invoking terminal.
  askpassTimed = pkgs.writeShellApplication {
    name = "askpass-timed";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      status=0
      timeout 180 ${askpass} "$@" || status=$?
      if [ "$status" -eq 124 ]; then
        echo "askpass: timed out after 3m" >&2
      fi
      exit "$status"
    '';
  };

  sudoRequest = pkgs.writeShellApplication {
    name = "sudo-request";
    runtimeInputs = [ pkgs.tailscale ];
    text = ''
      if [ "''${1:-}" = "--host" ]; then
        if [ "$#" -lt 3 ]; then
          echo "usage: sudo-request --host HOST COMMAND [ARG ...]" >&2
          exit 2
        fi
        host="$2"
        shift 2
        printf -v command '%q ' "$@"
        prompt="Authorize sudo on $host: $command"
        sudoCommand=(tailscale ssh "$host" "/run/wrappers/bin/sudo -k; /run/wrappers/bin/sudo -S -p \"\" -- $command; status=\$?; /run/wrappers/bin/sudo -k; exit \$status")
      else
        if [ "$#" -eq 0 ]; then
          echo "usage: sudo-request COMMAND [ARG ...]" >&2
          exit 2
        fi
        printf -v command '%q ' "$@"
        prompt="Authorize sudo: $command"
        sudoCommand=(/run/wrappers/bin/sudo -S -p "" -- "$@")
      fi

      status=0
      password="$(${lib.getExe askpassTimed} "$prompt")" || status=$?
      if [ "$status" -eq 124 ]; then
        echo "sudo-request: timed out" >&2
        exit 124
      fi
      [ "$status" -eq 0 ] && [ -n "$password" ] || exit 1

      status=0
      printf '%s\n' "$password" | "''${sudoCommand[@]}" || status=$?
      unset password
      /run/wrappers/bin/sudo -k
      exit "$status"
    '';
  };

  deployRequest = pkgs.writeShellApplication {
    name = "deploy-request";
    excludeShellChecks = [ "SC2016" ];
    text = ''
      if [ "''${1:-}" != "--host" ] || [ "$#" -lt 2 ]; then
        echo "usage: deploy-request --host HOST [ACTION] [ARG ...]" >&2
        exit 2
      fi

      export SSH_ASKPASS=${lib.getExe askpassTimed}
      export SSH_ASKPASS_REQUIRE=force
      export DISPLAY="''${DISPLAY:-:0}"
      export REBUILD_SSH_AGENT_SUDO=1

      exec ${sshAgent} ${pkgs.bash}/bin/bash -ec '
        ${sshAdd} "$HOME/.ssh/id_ed25519"
        exec rebuild "$@"
      ' deploy-request "$@"
    '';
  };

  sudoGrant = pkgs.writeShellApplication {
    name = "sudo-grant";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.systemd
    ];
    text = ''
      agentSocket="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/sudo-agent"

      case "''${1:-8h}" in
        status)
          SSH_AUTH_SOCK="$agentSocket" ${sshAdd} -l
          exit ;;
        revoke)
          SSH_AUTH_SOCK="$agentSocket" ${sshAdd} -D
          exit ;;
      esac

      if [ "$#" -gt 1 ]; then
        echo "usage: sudo-grant [DURATION|status|revoke]" >&2
        exit 2
      fi

      duration="''${1:-8h}"
      systemctl --user start sudo-agent.service
      for _ in $(seq 1 50); do
        [ -S "$agentSocket" ] && break
        sleep 0.1
      done
      if [ ! -S "$agentSocket" ]; then
        echo "sudo SSH agent did not start" >&2
        exit 1
      fi

      SSH_AUTH_SOCK="$agentSocket" ${sshAdd} -D >/dev/null
      SSH_AUTH_SOCK="$agentSocket" \
        SSH_ASKPASS=${lib.getExe askpassTimed} \
        SSH_ASKPASS_REQUIRE=force \
        DISPLAY="''${DISPLAY:-:0}" \
        ${sshAdd} -t "$duration" "$HOME/.ssh/id_ed25519"
      echo "sudo grant active for $duration"
    '';
  };

  sudoGranted = pkgs.writeShellApplication {
    name = "sudo-granted";
    text = ''
      if [ "$#" -eq 0 ]; then
        echo "usage: sudo-granted COMMAND [ARG ...]" >&2
        exit 2
      fi

      export SSH_AUTH_SOCK="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/sudo-agent"
      if ! ${sshAdd} -l >/dev/null 2>&1; then
        echo "no active sudo grant; run: sudo-grant 8h" >&2
        exit 1
      fi
      export REBUILD_SSH_AGENT_SUDO=1
      exec "$@"
    '';
  };
in

{
  options.local.desktop.plasma.enable = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "Whether to install the Plasma desktop alongside Hyprland.";
  };

  config = lib.mkMerge [
    {
      programs.firejail.enable = true;

      users.users.max.packages = [ pkgs.kdePackages.kate ];

      environment.systemPackages = [
        deployRequest
        sudoGrant
        sudoGranted
        sudoRequest
      ]
      ++ (with pkgs; [
        chromium
        vscode
        wayland-utils
        wl-clipboard
      ]);

      environment.etc."chromium/policies/managed/caelestia.json".source =
        "${config.users.users.max.home}/.local/state/caelestia/chromium-policy.json";

      services.printing.enable = true;

      services.logind.settings.Login.HandleLidSwitch = "ignore";

      security.rtkit.enable = true;
      services.pipewire = {
        enable = true;
        alsa.enable = true;
        alsa.support32Bit = true;
        pulse.enable = true;
        # The SPACETOUCH dongle (0666:0880) reports -42..0 dB but is silent below about -35 dB.
        wireplumber.extraConfig."51-spacetouch-soft-mixer"."monitor.alsa.rules" = [
          {
            matches = [ { "device.name" = "~alsa_card.usb-SPACETOUCH_USB_Audio.*"; } ];
            actions.update-props."api.alsa.soft-mixer" = true;
          }
        ];
        wireplumber.extraConfig."52-spacetouch-mic-below-internal"."monitor.alsa.rules" = [
          {
            matches = [ { "node.name" = "~alsa_input.usb-SPACETOUCH_USB_Audio.*"; } ];
            actions.update-props = {
              "priority.session" = 1000;
              "priority.driver" = 1000;
            };
          }
        ];
      };
      services.udev.extraRules = ''
        ACTION=="add", SUBSYSTEM=="sound", KERNEL=="controlC*", ATTRS{idVendor}=="0666", ATTRS{idProduct}=="0880", RUN+="${pkgs.alsa-utils}/bin/amixer -c %n set PCM 100%% unmute"
      '';

      # Discord's Krisp suppression is Windows/macOS only, so denoise in PipeWire.
      services.pipewire.extraConfig.pipewire."99-rnnoise-source" = {
        "context.modules" = [
          {
            name = "libpipewire-module-filter-chain";
            args = {
              "node.description" = "Noise Suppressed Microphone";
              "media.name" = "Noise Suppressed Microphone";
              "filter.graph".nodes = [
                {
                  type = "ladspa";
                  name = "rnnoise";
                  plugin = "${pkgs.rnnoise-plugin}/lib/ladspa/librnnoise_ladspa.so";
                  label = "noise_suppressor_mono";
                  control = {
                    "VAD Threshold (%)" = 50.0;
                    "VAD Grace Period (ms)" = 200;
                  };
                }
              ];
              "capture.props" = {
                "node.name" = "capture.rnnoise_source";
                "node.passive" = true;
                "audio.rate" = 48000;
              };
              "playback.props" = {
                "node.name" = "rnnoise_source";
                "media.class" = "Audio/Source";
                "audio.rate" = 48000;
              };
            };
          }
        ];
      };

      services.desktopManager.plasma6.enable = plasma;
      services.displayManager.sddm.enable = true;
      services.displayManager.sddm.wayland.enable = true;
      # weston's kiosk shell stops repainting after S3 resume and on output hotplug.
      services.displayManager.sddm.wayland.compositor = "kwin";
      # kwallet is disabled in home/common.nix, so kwallet-pam has nothing to unlock.
      security.pam.services = lib.mkIf plasma {
        login.kwallet.enable = lib.mkForce false;
        kde.kwallet.enable = lib.mkForce false;
      };

      services.xserver.xkb.layout = "gb";
      services.xserver.xkb.options = "caps:escape";
      hardware.keyboard.qmk.enable = true;

      programs.hyprland.enable = true;
      programs.hyprland.withUWSM = true;
      programs.hyprland.package = inputs.hyprland.packages."${pkgs.stdenv.hostPlatform.system}".hyprland;
    }

    (lib.mkIf (!plasma) {
      xdg.portal.extraPortals = [ pkgs.xdg-desktop-portal-gtk ];
      services.displayManager.sessionPackages = [ hyprlandSession ];
      services.displayManager.defaultSession = "hyprland-nowait";
      services.displayManager.sddm.theme = "catppuccin-mocha-mauve";
      environment.systemPackages = [ pkgs.catppuccin-sddm ];
      services.upower.enable = true;
      services.power-profiles-daemon.enable = true;
      # Upstream's After=multi-user.target queues the shell's D-Bus activation behind network-online.
      services.power-profiles-daemon.package = pkgs.power-profiles-daemon.overrideAttrs (old: {
        postFixup = (old.postFixup or "") + ''
          sed -i 's/^After=multi-user.target /After=/' $out/lib/systemd/system/power-profiles-daemon.service
        '';
      });
      users.users.max.packages = with pkgs.kdePackages; [
        dolphin
        okular
        ark
        gwenview
      ];
    })
  ];
}

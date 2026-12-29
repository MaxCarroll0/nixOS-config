# Home for the AMD desktop.

{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:

let
  headless = pkgs.writeShellApplication {
    name = "desktop-headless";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.systemd
      pkgs.uwsm
      inputs.hyprland.packages.${pkgs.stdenv.hostPlatform.system}.hyprland
    ];
    text = ''
      hyprctl dispatch 'hl.dsp.dpms({ action = "disable" })' || true
      timeout 5 systemctl --user stop 'app-*.scope' || systemctl --user kill --signal=SIGKILL 'app-*.scope' || true
      systemctl --user reset-failed 'app-*.scope' || true
      systemctl start --no-block headless-park.service || true
      uwsm stop
    '';
  };
in
{
  imports = [
    ./common.nix
    inputs.jobs.homeManagerModules.worker
  ];

  services.jobs-worker = {
    enable = true;
    remote = "https://pi.taild5b88a.ts.net/jobs";
    environmentFile = "/run/secrets/jobs-worker-env";
    environment = config.local.agentUsage.telemetry // {
      OLLAMA_URL = "http://127.0.0.1:11434";
      OTEL_RESOURCE_ATTRIBUTES = "usage.category=jobs/judge";
    };
  };

  systemd.user.services.jobs-worker.Service.ExecCondition = toString (
    pkgs.writeShellScript "jobs-pi-online" ''
      ${pkgs.tailscale}/bin/tailscale status --json \
        | ${lib.getExe pkgs.jq} -e '[.Peer[] | select(.HostName == "pi") | .Online] | any' > /dev/null
    ''
  );

  local.wm.enable = true;

  local.wm.caelestia.patches = [ ./patches/caelestia-headless.patch ];

  systemd.user.services.desktop-headless = {
    Unit.Description = "Close every graphical app and end the Hyprland session";
    Service = {
      Type = "oneshot";
      ExecStart = lib.getExe headless;
    };
  };

  home.activation.caelestiaIdleHeadless = lib.hm.dag.entryAfter [ "caelestiaUnits" ] ''
    f="${config.xdg.configHome}/caelestia/shell.json"
    ${lib.getExe pkgs.jq} '.general.idle.timeouts //= [
      {timeout: 180, idleAction: "lock"},
      {timeout: 300, idleAction: "dpms off", returnAction: "dpms on"},
      {timeout: 900, idleAction: ["systemctl", "--user", "start", "--no-block", "desktop-headless.service"]}
    ]' "$f" > "$f.tmp"
    mv "$f.tmp" "$f"
  '';

  wayland.windowManager.hyprland.extraConfig = lib.mkAfter ''
    hl.monitor({ output = "HDMI-A-1", disabled = true })
  '';

  xdg.configFile."hypr/hypr-user.lua".text = ''
    hl.config({ cursor = { no_hardware_cursors = 1 } })
  '';

  programs.btop = {
    enable = true;
    settings = {
      color_theme = "gruvbox_light";
      disable_mouse = true;
      freq_mode = "range";
      graph_symbol = "braille";
      proc_sorting = "cpu direct";
      vim_keys = true;
    };
  };
  xdg.configFile."btop/btop.conf".force = true;

  xdg.configFile."s-tui/s-tui.conf" = {
    force = true;
    text = ''
      [GraphControl]
      refresh = 2.0
      utf8 = True

      [Temp,Graphs]
      edge,0 = True
      iwlwifi_1,0 = True
      tctl,0 = True
      composite,0 = True

      [Frequency,Graphs]
      avg = True
      core 0 = True
      core 1 = True
      core 2 = True
      core 3 = True
      core 4 = True
      core 5 = True
      core 6 = True
      core 7 = True
      core 8 = True
      core 9 = True
      core 10 = True
      core 11 = True

      [Util,Graphs]
      avg = True
      core 0 = True
      core 1 = True
      core 2 = True
      core 3 = True
      core 4 = True
      core 5 = True
      core 6 = True
      core 7 = True
      core 8 = True
      core 9 = True
      core 10 = True
      core 11 = True

      [Power,Graphs]

      [Fan,Graphs]
      amdgpu,0 = True

      [Temp,Summaries]
      edge,0 = True
      iwlwifi_1,0 = True
      tctl,0 = True
      composite,0 = True

      [Frequency,Summaries]
      avg = True
      core 0 = True
      core 1 = True
      core 2 = True
      core 3 = True
      core 4 = True
      core 5 = True
      core 6 = True
      core 7 = True
      core 8 = True
      core 9 = True
      core 10 = True
      core 11 = True

      [Util,Summaries]
      avg = True
      core 0 = True
      core 1 = True
      core 2 = True
      core 3 = True
      core 4 = True
      core 5 = True
      core 6 = True
      core 7 = True
      core 8 = True
      core 9 = True
      core 10 = True
      core 11 = True

      [Power,Summaries]

      [Fan,Summaries]
      amdgpu,0 = True
    '';
  };

  xdg.configFile."wtf/config.yml" = {
    force = true;
    text = ''
      wtf:
        grid:
          columns: [80, 80]
          rows: [20]
        refreshInterval: 1
        mods:
          power_live:
            type: cmdrunner
            title: "power (live + 24h graphs)"
            cmd: "power-report"
            args: ["2", "24 hours"]
            pty: true
            enabled: true
            position:
              top: 0
              left: 0
              height: 1
              width: 1
            refreshInterval: 30
          power_stats:
            type: cmdrunner
            title: "historical min / avg / max"
            cmd: "power-stats"
            args: []
            enabled: true
            position:
              top: 0
              left: 1
              height: 1
              width: 1
            refreshInterval: 60
    '';
  };
}

# Agent usage: a permanent store on the host that runs the agents, fed by every other host.

{
  config,
  pkgs,
  lib,
  facts,
  ...
}:

let
  host = config.networking.hostName;
  rules = import ./rules.nix { inherit config lib; };
  yaml = pkgs.formats.yaml { };

  usagePort = 9098;
  storePort = 9096;
  store = "http://127.0.0.1:${toString storePort}";

  storeHost = lib.findFirst (name: facts.${name}.agentStore or false) null (lib.attrNames facts);
  isStore = host == storeHost;

  scrape = yaml.generate "agent-usage-scrape.yml" {
    global.scrape_interval = "15s";
    scrape_configs = [
      {
        job_name = "agent-usage";
        static_configs = [
          {
            targets = [ "127.0.0.1:${toString usagePort}" ];
            labels.instance = host;
          }
        ];
      }
    ];
  };

  hourlyRecords = pkgs.writeShellApplication {
    name = "agent-hourly-records";
    runtimeInputs = [
      pkgs.victoriametrics
      pkgs.coreutils
    ];
    text = ''
      exec vmalert \
        -rule=${yaml.generate "agent-rules.yml" { groups = rules.agents; }} \
        -datasource.url=${store} \
        -remoteWrite.url=${store} \
        -replay.timeFrom="$(date -u -d '7 days ago' +%Y-%m-%dT%H:00:00Z)" \
        -replay.timeTo="$(date -u +%Y-%m-%dT%H:00:00Z)" \
        -replay.rulesDelay=0 -replay.disableProgressBar
    '';
  };

  service = {
    DynamicUser = true;
    Restart = "always";
    RestartSec = "10s";
    Nice = 10;
  };
in

{
  config = lib.mkIf config.local.monitoring.exporter.enable (
    lib.mkMerge [
      (lib.mkIf isStore {
        systemd.services.agent-store = {
          description = "VictoriaMetrics store of agent usage";
          wantedBy = [ "multi-user.target" ];
          after = [ "network.target" ];
          serviceConfig = service // {
            ExecStart = lib.concatStringsSep " " [
              "${pkgs.victoriametrics}/bin/victoria-metrics"
              "-httpListenAddr=:${toString storePort}"
              "-retentionPeriod=100y"
              "-dedup.minScrapeInterval=1ms"
              "-memory.allowedBytes=128MiB"
              "-promscrape.config=${scrape}"
              "-storageDataPath=/var/lib/agent-store"
            ];
            StateDirectory = "agent-store";
          };
        };

        systemd.services.agent-hourly-records = {
          description = "Record agent usage per hour";
          after = [ "agent-store.service" ];
          serviceConfig = {
            Type = "oneshot";
            DynamicUser = true;
            Nice = 10;
            ExecStart = lib.getExe hourlyRecords;
          };
        };

        systemd.timers.agent-hourly-records = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "*:01";
            AccuracySec = "10s";
            Persistent = true;
          };
        };

        networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ storePort ];
      })

      (lib.mkIf (!isStore && facts.${host} ? standby) {
        systemd.services.agent-forward = {
          description = "Send agent usage to ${storeHost}";
          wantedBy = [ "multi-user.target" ];
          after = [
            "network.target"
            "tailscaled.service"
          ];
          serviceConfig = service // {
            ExecStart = lib.concatStringsSep " " [
              "${pkgs.victoriametrics}/bin/vmagent"
              "-httpListenAddr=127.0.0.1:8432"
              "-promscrape.config=${scrape}"
              "-remoteWrite.url=http://${facts.${storeHost}.tailscale}:${toString storePort}/api/v1/write"
              "-remoteWrite.tmpDataPath=/var/lib/agent-forward"
              "-remoteWrite.maxDiskUsagePerURL=1GB"
            ];
            StateDirectory = "agent-forward";
          };
        };
      })
    ]
  );
}

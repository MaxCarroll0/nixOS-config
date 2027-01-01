# Metrics: node_exporter everywhere, VictoriaMetrics live and history tiers, Grafana on the server.

{
  config,
  pkgs,
  lib,
  facts,
  ...
}:

let
  cfg = config.local.monitoring;
  nasHistory = config.local.nas.enable && config.local.nas.checkpoints.enable;

  rules = import ./rules.nix { inherit config lib; };
  dashboards = import ./dashboards.nix { inherit lib; };

  instanceName = lib.replaceStrings [ "_" ] [ "" ] config.networking.hostName;

  yaml = pkgs.formats.yaml { };
  json = pkgs.formats.json { };

  hiresPort = 9090;
  longtermPort = 9091;
  powerStatePort = 9093;
  fleetCachePort = 9095;
  agentUsagePort = 9098;

  fleetGatewayFile = "/etc/fleet-pushgateway";
  fleetForwardPort = 9097;

  standbys = lib.sort (a: b: a.rank < b.rank) (
    lib.mapAttrsToList (name: host: {
      inherit name;
      rank = host.standby;
      address = if name == config.networking.hostName then "127.0.0.1" else host.tailscale;
    }) (lib.filterAttrs (_: host: host ? standby) facts)
  );
  standbyAddresses = map (standby: standby.address) standbys;

  piWriteUrl = "http://${cfg.telemetry.serverAddress}:${toString hiresPort}/api/v1/write";
  cacheWriteUrl = address: "http://${address}:${toString fleetCachePort}/api/v1/write";
  writeRateLimit = "1000000";
  piQueueLimit = "2GB";
  cacheQueueLimit = "256MB";
  vmagentRouteFile = "/run/fleet-standby/vmagent.env";

  fleetHosts = lib.attrNames (lib.filterAttrs (_: host: host ? systems) facts);

  cacheMirrorConfig = yaml.generate "fleet-cache-mirror.yml" {
    global.scrape_interval = "5s";
    scrape_configs = [
      {
        job_name = "fleet-cache-mirror";
        honor_labels = true;
        honor_timestamps = true;
        metrics_path = "/federate";
        params = {
          "match[]" = [
            "{__name__=~\"(host|ts|psi|load|nix|fleet):.+\"}"
            "{__name__=~\"fleet_.+\"}"
            "{__name__=~\"agent_.+\"}"
            "{__name__=~\"nas_parity_.+\"}"
          ];
          max_lookback = [ "1m" ];
        };
        static_configs = [ { targets = [ "127.0.0.1:${toString hiresPort}" ]; } ];
        metric_relabel_configs = [
          {
            source_labels = [ "job" ];
            regex = "fleet-cache-mirror";
            target_label = "job";
            replacement = "";
          }
          {
            source_labels = [ "instance" ];
            regex = "127\\.0\\.0\\.1:${toString hiresPort}";
            target_label = "instance";
            replacement = "";
          }
        ];
      }
    ];
  };

  cacheScrapeConfig = yaml.generate "fleet-cache-scrape.yml" {
    global.scrape_interval = "1s";
    scrape_configs = [
      {
        job_name = "power-state";
        honor_labels = true;
        static_configs = [ { targets = [ "127.0.0.1:${toString powerStatePort}" ]; } ];
      }
    ];
  };

  fleetStandbyConfig = json.generate "fleet-standby.json" {
    self = config.networking.hostName;
    pi = {
      address = facts.pi.tailscale;
      port = hiresPort;
    };
    standbys = map (standby: {
      inherit (standby) name address;
      url = cacheWriteUrl standby.address;
    }) standbys;
    route = {
      path = vmagentRouteFile;
      pi = piWriteUrl;
      piQueue = piQueueLimit;
      cacheQueue = cacheQueueLimit;
      rateLimit = writeRateLimit;
    };
    cachePort = fleetCachePort;
    gatewayPort = powerStatePort;
    forwardPort = fleetForwardPort;
    state = "/var/lib/fleet-standby/state.json";
    retentionSeconds = 7 * 86400;
    handbackJobs = [
      "fleet_deploy"
      "host_power_state"
    ];
    vmalert = [
      "${pkgs.victoriametrics}/bin/vmalert"
      "-rule=${
        yaml.generate "fleet-collator-rules.yml" {
          groups = rules.collator {
            observer = instanceName;
            hosts = fleetHosts;
          };
        }
      }"
      "-datasource.url=http://127.0.0.1:${toString fleetCachePort}"
      "-remoteWrite.url=http://127.0.0.1:${toString fleetCachePort}"
      "-remoteWrite.flushInterval=5s"
      "-notifier.blackhole"
      "-httpListenAddr=127.0.0.1:8882"
    ];
  };

  vmScrapeConfig = yaml.generate "vm-scrape.yml" {
    global = {
      scrape_interval = "1s";
      scrape_timeout = "900ms";
    };
    scrape_configs = [
      {
        job_name = "power-state";
        honor_labels = true;
        static_configs = [ { targets = [ "127.0.0.1:${toString powerStatePort}" ]; } ];
      }
    ]
    ++ nodeJobs
    ++ [
      {
        job_name = "power-meter";
        scrape_interval = "5s";
        static_configs = lib.mapAttrsToList (instance: target: {
          targets = [ target ];
          labels.instance = instance;
        }) cfg.power.meters;
      }
      {
        job_name = "victoriametrics";
        scrape_interval = "15s";
        metric_relabel_configs = bucketDrops;
        static_configs = [
          {
            targets = [ "127.0.0.1:${toString hiresPort}" ];
            labels = {
              instance = instanceName;
              tier = "hires";
            };
          }
          {
            targets = [ "127.0.0.1:${toString longtermPort}" ];
            labels = {
              instance = instanceName;
              tier = "history";
            };
          }
        ];
      }
    ];
  };

  historyDataDir = "/var/lib/victoriametrics-history";

  energyRepair = pkgs.writeShellApplication {
    name = "vm-energy-repair";
    runtimeInputs = [
      config.services.victoriametrics.package
      pkgs.coreutils
    ];
    text = ''
      exec vmalert \
        -rule=${yaml.generate "energy-rules.yml" { groups = rules.energy; }} \
        -datasource.url=http://127.0.0.1:${toString hiresPort} \
        -remoteWrite.url=http://127.0.0.1:${toString longtermPort} \
        -replay.timeFrom="$(date -u -d '7 days ago' +%Y-%m-%dT%H:00:00Z)" \
        -replay.timeTo="$(date -u -d '2 minutes ago' +%Y-%m-%dT%H:%M:00Z)" \
        -replay.rulesDelay=0 -replay.disableProgressBar
    '';
  };

  rollupCopy = pkgs.writeShellApplication {
    name = "vm-rollup-copy";
    runtimeInputs = [
      pkgs.curl
      pkgs.gzip
      pkgs.jq
      pkgs.coreutils
    ];
    text = ''
      for port in ${toString hiresPort} ${toString longtermPort}; do
        curl --fail --silent --max-time 5 "http://127.0.0.1:$port/health" >/dev/null 2>&1 || exit 0
      done

      start=-3h
      backfill=$(curl --fail --silent --get \
        --data-urlencode 'query=min(min_over_time(fleet_backfill_from_seconds[2h]))' \
        "http://127.0.0.1:${toString hiresPort}/api/v1/query" \
        | jq -r '.data.result[0].value[1] // empty' || true)
      if [ -n "$backfill" ] && [ "''${backfill%.*}" -lt "$(( $(date +%s) - 10800 ))" ]; then
        start=''${backfill%.*}
      fi

      curl --fail --silent --show-error --get \
        --data-urlencode 'match[]={__name__=~".*:1h(_max|_min)?"}' \
        --data-urlencode "start=$start" \
        "http://127.0.0.1:${toString hiresPort}/api/v1/export" \
      | curl --fail --silent --show-error --data-binary @- \
        "http://127.0.0.1:${toString longtermPort}/api/v1/import"
    '';
  };

  powerStateReporter = pkgs.writeShellApplication {
    name = "report-power-state";
    runtimeInputs = [ pkgs.curl ];
    text = ''
      state="$1"
      case "$state" in
        running|S3|S5) ;;
        *) exit 2 ;;
      esac
      direct=${config.local.monitoring.telemetry.serverAddress}:${toString powerStatePort}
      push() {
        printf 'host_power_state{state="%s"} 1\n' "$state" \
          | curl --fail --silent --show-error --max-time 5 --retry 2 \
            --data-binary @- "http://$1/metrics/job/host_power_state/instance/${instanceName}"
      }
      if [ -r ${fleetGatewayFile} ] && push "$(< ${fleetGatewayFile})"; then
        exit 0
      fi
      push "$direct"
    '';
  };

  alertDurationTracker = pkgs.writeShellApplication {
    name = "track-grafana-alert-durations";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.jq
    ];
    text = ''
      set -euo pipefail

      state="$STATE_DIRECTORY/active.json"
      previous='{}'
      if [ -s "$state" ] && jq -e . "$state" >/dev/null 2>&1; then
        previous=$(cat "$state")
      fi
      response=$(curl --fail --silent --show-error --get \
        --data-urlencode 'query=GRAFANA_ALERTS{grafana_alertstate=~"pending|alerting|recovering"}' \
        http://127.0.0.1:${toString hiresPort}/api/v1/query)
      active=$(jq -c '
        [ .data.result[]? | .metric
          | with_entries(select(.key as $key | ["alert_uid", "instance", "name", "mountpoint", "peer", "device", "host", "project", "failed_package", "trace_id", "id"] | index($key)))
          | select(.alert_uid != null)
          | { labels: ., key: (to_entries | sort_by(.key) | tojson) }
        ] | unique_by(.key)
      ' <<<"$response")
      now=$(date +%s)
      next=$(jq -c --argjson previous "$previous" --argjson active "$active" --argjson now "$now" '
        reduce $active[] as $alert ({}; .[$alert.key] = ($previous[$alert.key] // ($now | tonumber)))
      ')
      tmp="$state.$$"
      printf '%s\n' "$next" > "$tmp"
      mv "$tmp" "$state"

      {
        echo '# HELP grafana_alert_sustained_since_seconds Unix time when this Grafana alert condition first became pending.'
        echo '# TYPE grafana_alert_sustained_since_seconds gauge'
        jq -r '
          to_entries[]
          | .value as $since
          | (.key | fromjson | to_entries | sort_by(.key)
             | map(.key + "=" + (.value | @json)) | join(",")) as $labels
          | "grafana_alert_sustained_since_seconds{" + $labels + "} " + ($since | tostring)
        ' <<<"$next"
      } | curl --fail --silent --show-error --request PUT --data-binary @- \
        http://127.0.0.1:${toString powerStatePort}/metrics/job/grafana_alert_duration
    '';
  };

  ruleFile = name: groups: yaml.generate "${name}.yml" { inherit groups; };

  slowCollectors = [
    "systemd"
    "filesystem"
  ];

  nodeJobs =
    map
      (
        job:
        {
          inherit (job) job_name params;
          metric_relabel_configs = nodeDrops;
          static_configs = [
            {
              targets = [ "127.0.0.1:${toString config.services.prometheus.exporters.node.port}" ];
              labels.instance = instanceName;
            }
          ];
        }
        // lib.optionalAttrs (job ? scrape_interval) {
          inherit (job) scrape_interval scrape_timeout;
        }
      )
      [
        {
          job_name = "node";
          params."exclude[]" = slowCollectors;
        }
        {
          job_name = "node-slow";
          params."collect[]" = slowCollectors;
          scrape_interval = "60s";
          scrape_timeout = "10s";
        }
      ];

  nodeDrops = [
    {
      source_labels = [
        "__name__"
        "state"
      ];
      separator = ";";
      regex = "node_systemd_unit_state;(active|activating|deactivating|inactive)";
      action = "drop";
    }
    {
      source_labels = [ "__name__" ];
      regex = "node_cpu_guest_seconds_total|node_cpu_scaling_governor|node_scrape_collector_duration_seconds";
      action = "drop";
    }
  ];

  bucketDrops = [
    {
      source_labels = [ "__name__" ];
      regex = ".*_bucket";
      action = "drop";
    }
  ];

  datasource = name: uid: port: {
    inherit name uid;
    type = "prometheus";
    access = "proxy";
    url = "http://127.0.0.1:${toString port}";
    isDefault = uid == "prometheus-lt";
    jsonData = {
      timeInterval = if port == longtermPort then "1h" else "1s";
      prometheusType = "Prometheus";
    };
  };

  dashboardDir =
    folder:
    pkgs.linkFarm "grafana-dashboards-${folder}" (
      lib.mapAttrsToList (name: value: {
        inherit name;
        path = json.generate name value;
      }) dashboards.${folder}
    );

  dashboardProvider = name: folder: {
    inherit name folder;
    orgId = 1;
    type = "file";
    options.path = dashboardDir name;
    allowUiUpdates = false;
  };
in

{
  imports = [
    ./power-model.nix
    ./smart.nix
    ./telemetry.nix
    ./textfile.nix
  ];

  options.local.monitoring = {
    exporter.enable = lib.mkEnableOption "node_exporter and its textfile collectors";

    exporter.hwmonChipExclude = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "Regex of hwmon chips that node_exporter must not read; default empty.";
    };

    exporter.scrapeCadenceOverrides = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            collector = lib.mkOption {
              type = lib.types.enum [ "hwmon" ];
              default = "hwmon";
              description = "Collector whose metrics use the overridden scrape cadence; default hwmon.";
            };
            match = lib.mkOption {
              type = lib.types.str;
              description = "Regex matching the node_exporter chip labels that use this cadence.";
            };
            interval = lib.mkOption {
              type = lib.types.str;
              description = "Systemd time span between samples, for example 5s.";
            };
            onlyWhenActive = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Whether matched drive sensors are sampled only while their disk is active; default off.";
            };
          };
        }
      );
      default = { };
      description = "Named scrape cadence overrides, sampled independently of the main exporter cadence; default none.";
    };

    server.enable = lib.mkEnableOption "the Prometheus tiers";

    grafana.enable = lib.mkEnableOption "Grafana with the provisioned dashboards";

    grafana.domain = lib.mkOption {
      type = lib.types.str;
      default = "localhost";
      description = "Hostname Grafana believes it is served as, used to build redirects; default localhost.";
    };

    grafana.path = lib.mkOption {
      type = lib.types.strMatching "/(([^/]+/)+)?";
      default = "/";
      description = "URL path Grafana is served under behind the proxy.";
    };

    grafana.anonymousViewer = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Whether a request without an identity may read the dashboards; default off.";
    };

    piFirmware.enable = lib.mkEnableOption "Raspberry Pi firmware and PMIC telemetry";

    # Since Linux 5.10 the RAPL counters are root-only; the rapl collector sees nothing otherwise.
    userReadable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Whether the RAPL energy counters are readable by the powermon group; default off.";
    };

    tailscaleGuests = lib.mkOption {
      type = lib.types.attrsOf lib.types.package;
      default = { };
      description = "Map of guest name to a command printing its tailscale status JSON, exported as that guest's peer traffic; default none.";
    };

    sensorNames = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        "k10temp:temp1" = "CPU Tctl";
      };
      description = "Map of chip:sensor to the caption shown on graphs; default none.";
    };

    targets = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        pi = "${facts.pi.tailscale}:9100";
      };
      description = "Extra node_exporter targets to scrape, as host:port keyed by instance label; default none.";
    };

    totalPower = {
      tariffPencePerKwh = lib.mkOption {
        type = lib.types.number;
        default = 25;
        description = "Electricity price in pence per kWh used for the cost panels; default 25.";
      };
    };

    fleetCache.enable = lib.mkOption {
      type = lib.types.bool;
      default = facts.${config.networking.hostName} ? standby;
      defaultText = lib.literalExpression "facts.\${networking.hostName} ? standby";
      description = "Runs a 7-day fleet metrics cache on port 9095 and stands in for the pi while it is off; default on for hosts with a standby rank in facts.";
    };

    retention = {
      hires = lib.mkOption {
        type = lib.types.str;
        default = "7d";
        description = "Retention of the 1-second tier; default 7d.";
      };

      longterm = lib.mkOption {
        type = lib.types.str;
        default = "2y";
        description = "Retention of the 1-minute tier; default 2y.";
      };
    };

    alerts = {
      cpuTempCelsius = lib.mkOption {
        type = lib.types.number;
        default = 85;
        description = "CPU temperature in degrees Celsius that raises a warning; default 85.";
      };
      cpuCriticalCelsius = lib.mkOption {
        type = lib.types.number;
        default = 95;
        description = "CPU temperature in degrees Celsius that raises a critical alert; default 95.";
      };
      gpuTempCelsius = lib.mkOption {
        type = lib.types.number;
        default = 90;
        description = "GPU temperature in degrees Celsius that raises a warning; default 90.";
      };
      nvmeTempCelsius = lib.mkOption {
        type = lib.types.number;
        default = 70;
        description = "NVMe temperature in degrees Celsius that raises a warning; default 70.";
      };
      driveTempCelsius = lib.mkOption {
        type = lib.types.number;
        default = 50;
        description = "Spinning disk temperature in degrees Celsius that raises a warning; default 50.";
      };
      vrmTempCelsius = lib.mkOption {
        type = lib.types.number;
        default = 100;
        description = "Board VRM temperature in degrees Celsius that raises a warning; default 100.";
      };
      powerWatts = lib.mkOption {
        type = lib.types.number;
        default = 400;
        description = "Sustained total draw in watts that raises a warning; default 400.";
      };
      filesystemFreeRatio = lib.mkOption {
        type = lib.types.number;
        default = 0.1;
        description = "Free space fraction below which a filesystem alerts; default 0.1.";
      };

      inodeFreeRatio = lib.mkOption {
        type = lib.types.number;
        default = 0.1;
        description = "Free inode fraction below which a filesystem alerts; default 0.1.";
      };

      reallocatedSectors = lib.mkOption {
        type = lib.types.number;
        default = 0;
        description = "Reallocated sector count at which a drive alerts; default 0.";
      };

      smartStaleSeconds = lib.mkOption {
        type = lib.types.number;
        default = 172800;
        description = "Seconds since the newest SMART read after which a drive counts as unreadable; default 172800.";
      };

      ssdWearRatio = lib.mkOption {
        type = lib.types.number;
        default = 0.8;
        description = "Fraction of rated write endurance consumed at which a drive alerts; default 0.8.";
      };

      thrashScore = lib.mkOption {
        type = lib.types.number;
        default = 0.25;
        description = "Pressure score at which the machine counts as thrashing; default 0.25.";
      };

      swapInPagesPerSecond = lib.mkOption {
        type = lib.types.number;
        default = 200;
        description = "Pages per second read back from swap at which an alert fires; default 200.";
      };

      diskLatencySeconds = lib.mkOption {
        type = lib.types.number;
        default = 0.5;
        description = "Mean read latency in seconds above which a drive alerts; default 0.5.";
      };
    };
  };

  config = lib.mkMerge [
    {
      warnings =
        lib.optional (cfg.exporter.enable && cfg.sensorNames == { })
          "local.monitoring.exporter is enabled with no sensorNames, so hwmon graphs will show raw chip:sensor labels.";
    }

    (lib.mkIf cfg.exporter.enable {
      services.prometheus.exporters.node = {
        enable = true;
        listenAddress = "0.0.0.0";
        enabledCollectors = [
          "hwmon"
          "cpufreq"
          "textfile"
          "systemd"
          "pressure"
        ]
        ++ lib.optionals pkgs.stdenv.hostPlatform.isx86 [ "rapl" ];
        extraFlags = [
          "--collector.filesystem.fs-types-exclude=^(autofs|binfmt_misc|bpf|cgroup2?|configfs|debugfs|devpts|devtmpfs|fusectl|hugetlbfs|iso9660|mqueue|nsfs|overlay|proc|procfs|pstore|rpc_pipefs|securityfs|selinuxfs|squashfs|erofs|sysfs|tracefs|cifs|smb3|nfs4?|fuse\\.sshfs)$"
          "--no-collector.powersupplyclass"
          "--no-collector.thermal_zone"
        ];
      };

      networking.firewall.interfaces.tailscale0.allowedTCPPorts = [
        config.services.prometheus.exporters.node.port
      ];

      environment.etc."systemd/system-sleep/report-power-state" = {
        mode = "0755";
        source = pkgs.writeShellScript "report-power-state-sleep" ''
          case "$1" in
            pre)
              ${pkgs.coreutils}/bin/timeout 2 \
                ${powerStateReporter}/bin/report-power-state S3 || true
              ;;
            post)
              ${config.systemd.package}/bin/systemctl restart --no-block \
                report-power-state-running.service
              ;;
          esac
        '';
      };

      systemd.services.report-power-state-running = {
        description = "Report that this host is running";
        wantedBy = [ "multi-user.target" ];
        after = [
          "network-online.target"
          "tailscaled.service"
        ];
        wants = [ "network-online.target" ];
        restartIfChanged = false;
        script = "until ${powerStateReporter}/bin/report-power-state running; do sleep 15; done";
        serviceConfig.Type = "simple";
      };

      powerManagement.powerDownCommands = lib.mkAfter ''
        ${pkgs.coreutils}/bin/timeout 2 \
          ${powerStateReporter}/bin/report-power-state S5 || true
      '';
    })

    (lib.mkIf (cfg.exporter.enable && !cfg.server.enable) {
      systemd.services.vmagent = {
        startLimitIntervalSec = 0;
        environment = {
          remoteWrite_flushInterval = "5s";
          remoteWrite_url = lib.concatStringsSep "," ([ piWriteUrl ] ++ map cacheWriteUrl standbyAddresses);
          remoteWrite_maxDiskUsagePerURL = lib.concatStringsSep "," (
            [ piQueueLimit ] ++ map (_: cacheQueueLimit) standbyAddresses
          );
          remoteWrite_rateLimit = lib.concatStringsSep "," (
            map (_: writeRateLimit) ([ piWriteUrl ] ++ standbyAddresses)
          );
        };
        serviceConfig = {
          Restart = lib.mkForce "always";
          RestartSec = "30s";
          EnvironmentFile = "-${vmagentRouteFile}";
        };
      };

      systemd.paths.vmagent-route = {
        wantedBy = [ "multi-user.target" ];
        pathConfig.PathChanged = vmagentRouteFile;
      };

      systemd.services.vmagent-route = {
        description = "Restart vmagent onto the write targets fleet-standby chose";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${config.systemd.package}/bin/systemctl try-restart vmagent.service";
        };
      };

      services.vmagent = {
        enable = true;
        extraArgs = [
          "-remoteWrite.tmpDataPath=%C/vmagent/remote_write_tmp"
          "-envflag.enable"
        ];
        prometheusConfig = {
          global = {
            scrape_interval = "1s";
            scrape_timeout = "900ms";
          };
          scrape_configs = nodeJobs ++ [
            {
              job_name = "agent-usage";
              scrape_interval = "15s";
              static_configs = [
                {
                  targets = [ "127.0.0.1:${toString agentUsagePort}" ];
                  labels.instance = instanceName;
                }
              ];
            }
          ];
        };
      };
    })

    (lib.mkIf cfg.userReadable {
      users.groups.powermon = { };
      users.users.max.extraGroups = [ "powermon" ];

      services.udev.extraRules = ''
        SUBSYSTEM=="powercap", ACTION=="add", RUN+="${pkgs.coreutils}/bin/chgrp -R powermon /sys%p", RUN+="${pkgs.coreutils}/bin/chmod -R g=u /sys%p"
      '';

      systemd.services.powercap-permissions = {
        description = "Allow the powermon group to read energy counters";
        wantedBy = [ "multi-user.target" ];
        after = [ "systemd-modules-load.service" ];
        serviceConfig.Type = "oneshot";
        script = ''
          for energy in /sys/class/powercap/*/energy_uj; do
            [ -e "$energy" ] || continue
            chgrp powermon "$energy"
            chmod g+r "$energy"
          done
        '';
      };

      systemd.services.prometheus-node-exporter.serviceConfig.SupplementaryGroups = [ "powermon" ];
    })

    (lib.mkIf cfg.fleetCache.enable {
      systemd.services.victoriametrics-fleet-cache = {
        description = "VictoriaMetrics fleet cache";
        wantedBy = [ "multi-user.target" ];
        after = [ "network.target" ];
        serviceConfig = {
          ExecStart = lib.concatStringsSep " " [
            "${pkgs.victoriametrics}/bin/victoria-metrics"
            "-httpListenAddr=:${toString fleetCachePort}"
            "-retentionPeriod=7d"
            "-dedup.minScrapeInterval=1ms"
            "-search.maxStalenessInterval=2h"
            "-promscrape.config=${cacheScrapeConfig}"
            "-storageDataPath=/var/lib/victoriametrics-fleet-cache"
          ];
          DynamicUser = true;
          StateDirectory = "victoriametrics-fleet-cache";
          Restart = "always";
          RestartSec = "10s";
          Nice = 10;
        };
      };

      services.prometheus.pushgateway = {
        enable = true;
        persistMetrics = true;
        web.listen-address = "0.0.0.0:${toString powerStatePort}";
      };

      systemd.services.fleet-standby = {
        description = "Elect the fleet collator while the pi is down and hand its data back";
        wantedBy = [ "multi-user.target" ];
        after = [
          "victoriametrics-fleet-cache.service"
          "pushgateway.service"
          "tailscaled.service"
        ];
        serviceConfig = {
          ExecStart = "${pkgs.python3}/bin/python3 -I ${./fleet-standby.py} ${fleetStandbyConfig}";
          DynamicUser = true;
          StateDirectory = "fleet-standby";
          RuntimeDirectory = "fleet-standby";
          Restart = "always";
          RestartSec = "10s";
          Nice = 10;
        };
      };

      environment.etc."fleet-pushgateway".text = "127.0.0.1:${toString fleetForwardPort}";

      networking.firewall.interfaces.tailscale0.allowedTCPPorts = [
        fleetCachePort
        powerStatePort
      ];
    })

    (lib.mkIf cfg.server.enable {
      systemd.services.fleet-cache-mirror = {
        description = "Mirror the pi's recorded fleet series into the standby caches";
        wantedBy = [ "multi-user.target" ];
        after = [
          "victoriametrics.service"
          "tailscaled.service"
        ];
        serviceConfig = {
          ExecStart = lib.concatStringsSep " " (
            [
              "${pkgs.victoriametrics}/bin/vmagent"
              "-httpListenAddr=127.0.0.1:8431"
              "-promscrape.config=${cacheMirrorConfig}"
              "-remoteWrite.tmpDataPath=/var/lib/fleet-cache-mirror"
              "-remoteWrite.maxDiskUsagePerURL=256MB"
              "-remoteWrite.flushInterval=5s"
            ]
            ++ map (
              address: "-remoteWrite.url=http://${address}:${toString fleetCachePort}/api/v1/write"
            ) standbyAddresses
          );
          DynamicUser = true;
          StateDirectory = "fleet-cache-mirror";
          Restart = "always";
          RestartSec = "30s";
          Nice = 10;
        };
      };

      services.victoriametrics = {
        enable = true;
        listenAddress = "0.0.0.0:${toString hiresPort}";
        retentionPeriod = cfg.retention.hires;
        extraOptions = [
          "-promscrape.config=${vmScrapeConfig}"
          "-search.maxStalenessInterval=2h"
          "-dedup.minScrapeInterval=1ms"
        ];
      };

      systemd.services.victoriametrics-history = {
        description = "VictoriaMetrics history tier";
        wantedBy = [ "multi-user.target" ];
        after = [ "network.target" ];
        serviceConfig = {
          ExecStart = lib.concatStringsSep " " [
            "${config.services.victoriametrics.package}/bin/victoria-metrics"
            "-httpListenAddr=127.0.0.1:${toString longtermPort}"
            "-retentionPeriod=100y"
            "-dedup.minScrapeInterval=1ms"
            "-storageDataPath=${historyDataDir}"
          ];
          DynamicUser = true;
          StateDirectory = "victoriametrics-history";
          Restart = "always";
          RestartSec = "10s";
        };
      };

      services.vmalert.instances.main = {
        enable = true;
        settings = {
          "datasource.url" = "http://127.0.0.1:${toString hiresPort}";
          "remoteWrite.url" = "http://127.0.0.1:${toString hiresPort}";
          "remoteRead.url" = "http://127.0.0.1:${toString hiresPort}";
          "notifier.blackhole" = true;
          "evaluationInterval" = "1s";
        };
        rules.groups = rules.hires ++ rules.hourly;
      };

      services.vmalert.instances.energy = {
        enable = true;
        settings = {
          "httpListenAddr" = "127.0.0.1:8881";
          "datasource.url" = "http://127.0.0.1:${toString hiresPort}";
          "remoteWrite.url" = "http://127.0.0.1:${toString longtermPort}";
          "remoteRead.url" = "http://127.0.0.1:${toString longtermPort}";
          "notifier.blackhole" = true;
          "rule.evalDelay" = "1m";
        };
        rules.groups = rules.energy;
      };

      systemd.services.vm-energy-repair = {
        description = "Repair minute energy totals from retained power samples";
        after = [
          "victoriametrics.service"
          "victoriametrics-history.service"
        ];
        serviceConfig = {
          Type = "oneshot";
          DynamicUser = true;
          ExecStart = lib.getExe energyRepair;
        };
      };

      systemd.timers.vm-energy-repair = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnActiveSec = "3m";
          OnUnitActiveSec = "1h";
        };
      };

      systemd.services.vm-rollup-copy = {
        description = "Copy 1h rollups into the history tier";
        after = [ "victoriametrics.service" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe rollupCopy;
        };
      };

      systemd.timers.vm-rollup-copy = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnActiveSec = "1h";
          OnUnitActiveSec = "1h";
          RandomizedDelaySec = "5m";
        };
      };

      services.prometheus.pushgateway = {
        enable = true;
        persistMetrics = true;
        web.listen-address = "0.0.0.0:${toString powerStatePort}";
      };

      networking.firewall.interfaces.tailscale0.allowedTCPPorts = [
        hiresPort
        powerStatePort
      ];

    })

    (lib.mkIf cfg.grafana.enable {
      sops.secrets."grafana-secret-key".owner = "grafana";
      sops.secrets."grafana-admin-password".owner = "grafana";
      systemd.services.grafana = {
        after = [ "sops-install-secrets.service" ];
        wants = [ "sops-install-secrets.service" ];
        environment = {
          GOMEMLIMIT = "144MiB";
          GOGC = "40";
        };
        serviceConfig.MemoryHigh = "224M";
      };

      services.grafana = {
        enable = true;
        declarativePlugins = [
          pkgs.grafanaPlugins.grafana-metricsdrilldown-app
        ]
        ++ lib.optional nasHistory pkgs.grafanaPlugins.frser-sqlite-datasource;
        settings.server = {
          http_addr = "127.0.0.1";
          http_port = 3000;
          domain = cfg.grafana.domain;
          root_url = "%(protocol)s://%(domain)s${cfg.grafana.path}";
          serve_from_sub_path = cfg.grafana.path != "/";
        };
        settings.dashboards.default_home_dashboard_path = "${dashboardDir "overview"}/home.json";
        settings.security.secret_key = "$__file{${config.sops.secrets."grafana-secret-key".path}}";
        settings.security.admin_password = "$__file{${config.sops.secrets."grafana-admin-password".path}}";
        settings."unified_alerting.state_history" = {
          enabled = true;
          backend = "annotations";
        };
        settings.feature_toggles.enable = "alertingCentralAlertHistory";
        settings.analytics = {
          reporting_enabled = false;
          check_for_updates = false;
          check_for_plugin_updates = false;
        };
        settings.live.max_connections = 0;
        settings."auth.anonymous" = {
          enabled = cfg.grafana.anonymousViewer;
          org_role = "Viewer";
          hide_version = true;
        };
        settings."auth.proxy" = {
          enabled = true;
          header_name = "Tailscale-User-Login";
          header_property = "username";
          auto_sign_up = true;
          enable_login_token = true;
          whitelist = "127.0.0.1, ::1";
          headers = "Name:Tailscale-User-Name";
        };
        settings.users = {
          auto_assign_org = true;
          auto_assign_org_role = "Admin";
        };

        provision.datasources.settings = {
          apiVersion = 1;
          deleteDatasources = [
            {
              name = "Loki";
              orgId = 1;
            }
            {
              name = "Tempo";
              orgId = 1;
            }
            {
              name = "Prometheus (1s)";
              orgId = 1;
            }
            {
              name = "Prometheus (1m)";
              orgId = 1;
            }
            {
              name = "Prometheus (1h)";
              orgId = 1;
            }
          ];
          datasources = [
            (datasource "Live (1s, 7d)" "prometheus" hiresPort)
            (datasource "Live (1s, 7d) default" "prometheus-lt" hiresPort)
            (datasource "History (1h, forever)" "prometheus-archive" longtermPort)
          ]
          ++ lib.optional nasHistory {
            name = "NAS history";
            uid = "nas-history";
            type = "frser-sqlite-datasource";
            access = "proxy";
            jsonData = {
              path = config.local.nas.checkpoints.indexDb;
              pathOptions = "mode=ro";
            };
          };
        };

        provision.dashboards.settings = {
          apiVersion = 1;
          providers = [
            (dashboardProvider "overview" "Overview")
            (dashboardProvider "metrics" "Metrics")
            (dashboardProvider "archive" "Archive")
          ];
        };

        provision.alerting.rules.settings = {
          apiVersion = 1;
          groups = [
            {
              orgId = 1;
              name = "thresholds";
              folder = "Alerts";
              interval = "1m";
              rules = rules.alerts;
            }
          ];
        };
      };

      # admin_password applies only when Grafana first creates its database.
      systemd.services.grafana-admin-password = {
        description = "Reset the Grafana admin password from sops";
        wantedBy = [ "multi-user.target" ];
        after = [ "grafana.service" ];
        wants = [ "grafana.service" ];
        serviceConfig = {
          Type = "oneshot";
          User = "grafana";
          StateDirectory = "grafana";
          WorkingDirectory = "/var/lib/grafana";
          ExecStart = pkgs.writeShellScript "grafana-admin-password" ''
            exec ${config.services.grafana.package}/bin/grafana cli \
              --homepath ${config.services.grafana.package}/share/grafana \
              --configOverrides "cfg:default.paths.data=/var/lib/grafana" \
              admin reset-admin-password "$(cat ${config.sops.secrets."grafana-admin-password".path})"
          '';
        };
      };

      systemd.services.grafana-alert-duration-tracker = {
        description = "Track Grafana alert condition start times";
        after = [
          "grafana.service"
          "pushgateway.service"
        ];
        wants = [ "pushgateway.service" ];
        serviceConfig = {
          Type = "oneshot";
          DynamicUser = true;
          StateDirectory = "grafana-alert-duration-tracker";
          ExecCondition = "${pkgs.curl}/bin/curl --fail --silent --max-time 5 http://127.0.0.1:${toString hiresPort}/health";
          ExecStart = lib.getExe alertDurationTracker;
        };
      };

      systemd.timers.grafana-alert-duration-tracker = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "2m";
          OnUnitActiveSec = "1m";
          AccuracySec = "1s";
        };
      };
    })
  ];
}

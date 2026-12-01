# A PWM fan on a GPIO hardware-PWM channel, curved off drive temperature.

{
  config,
  pkgs,
  lib,
  ...
}:

let
  cfg = config.local.gpioPwmFan;

  runDir = "/run/gpio-pwm-fan";
  pwmPath = "${runDir}/pwm";

  # RP1 exposes pwm0 and pwm1; GPIO12/13 live on the lower-addressed one.
  resolveChip = ''
    chip=$(
      for c in /sys/class/pwm/pwmchip*; do
        dev=$(readlink -f "$c/device" 2>/dev/null) || continue
        case "$dev" in
          *.pwm) echo "''${dev##*/} $c" ;;
        esac
      done | sort | head -n1 | cut -d' ' -f2
    )
    if [ -z "$chip" ]; then
      echo "no hardware PWM chip found; is the pwm overlay enabled?" >&2
      exit 1
    fi
  '';

  init = pkgs.writeShellApplication {
    name = "gpio-pwm-fan-init";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      ${resolveChip}

      pwm=$chip/pwm${toString cfg.channel}
      if [ ! -d "$pwm" ]; then
        echo ${toString cfg.channel} > "$chip/export"
      fi

      for _ in $(seq 50); do
        if [ -w "$pwm/period" ]; then
          break
        fi
        sleep 0.1
      done

      echo 0 > "$pwm/duty_cycle"
      echo ${toString cfg.periodNs} > "$pwm/period"
      echo 1 > "$pwm/enable"

      mkdir -p ${runDir}
      ln -sfn "$pwm" ${pwmPath}
    '';
  };

  speedPoints = lib.concatMapStringsSep " " (
    p: "${toString p.speed}:${toString p.duty}"
  ) cfg.speedMap;

  setPwm = pkgs.writeShellApplication {
    name = "gpio-pwm-fan-set";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      value=''${1:?usage: gpio-pwm-fan-set 0..255}
      period=$(cat ${pwmPath}/period)
      current=$(cat ${pwmPath}/duty_cycle)
      speed=$(( value * 100 / 255 ))
      duty=0
      if [ "$value" -gt 0 ]; then
        prev_s=0
        prev_d=0
        for point in ${speedPoints}; do
          s=''${point%:*}
          d=''${point#*:}
          if [ "$speed" -ge "$s" ] || [ "$prev_s" -eq 0 ]; then
            duty=$d
          elif [ "$speed" -gt "$prev_s" ]; then
            duty=$(( prev_d + (speed - prev_s) * (d - prev_d) / (s - prev_s) ))
          fi
          prev_s=$s
          prev_d=$d
        done
      fi
      target=$(( duty * period / 100 ))
      if [ "$current" -eq 0 ] && [ "$target" -gt 0 ]; then
        echo "$period" > ${pwmPath}/duty_cycle
        sleep ${toString cfg.kickSeconds}
      fi
      echo "$target" > ${pwmPath}/duty_cycle
      echo "$value" > ${runDir}/value
    '';
  };

  getPwm = pkgs.writeShellApplication {
    name = "gpio-pwm-fan-get";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      if [ -s ${runDir}/value ]; then
        cat ${runDir}/value
      else
        period=$(cat ${pwmPath}/period)
        duty=$(cat ${pwmPath}/duty_cycle)
        echo $(( duty * 255 / period ))
      fi
    '';
  };

  # Reading drivetemp resets the spin-down timer on some drives; hdparm -C does not.
  driveTemp = pkgs.writeShellApplication {
    name = "drive-temp-millicelsius";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.hdparm
    ];
    text = ''
      found=0
      max=0
      for name in /sys/class/hwmon/*/name; do
        if [ "$(cat "$name")" != "drivetemp" ]; then
          continue
        fi
        found=1
        chip=''${name%/name}

        asleep=0
        for block in "$chip"/device/block/*; do
          if [ -e "$block" ] && ! hdparm -C "/dev/''${block##*/}" | grep -q "active/idle"; then
            asleep=1
          fi
        done
        if [ "$asleep" -eq 1 ]; then
          continue
        fi

        for input in "$chip"/temp*_input; do
          if [ -r "$input" ]; then
            value=$(cat "$input")
            if [ "$value" -gt "$max" ]; then
              max=$value
            fi
          fi
        done
      done
      last=/run/drive-temp-millicelsius
      if [ "$found" -eq 0 ]; then
        echo ${toString cfg.noSensorMillicelsius}
      elif [ "$max" -gt 0 ]; then
        echo "$max" | tee "$last"
      elif [ -s "$last" ]; then
        cat "$last"
      else
        echo ${toString cfg.asleepMillicelsius}
      fi
    '';
  };

  failsafeValue = cfg.failsafePercent * 255 / 100;
in

{
  options.local.gpioPwmFan = {
    enable = lib.mkEnableOption "PWM fan on a GPIO hardware-PWM channel";

    channel = lib.mkOption {
      type = lib.types.int;
      default = 0;
      description = "RP1 PWM0 channel to export: 0 GPIO12, 1 GPIO13, 2 GPIO18, 3 GPIO19.";
    };

    periodNs = lib.mkOption {
      type = lib.types.int;
      default = 40000;
      description = "PWM period; the 4-wire fan spec asks for 25 kHz.";
    };

    speedMap = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          options.speed = lib.mkOption {
            type = lib.types.ints.between 1 100;
            description = "Measured speed as a percentage of the speed at full duty.";
          };
          options.duty = lib.mkOption {
            type = lib.types.ints.between 1 100;
            description = "Duty cycle percentage that produces it.";
          };
        }
      );
      default = [
        {
          speed = 100;
          duty = 100;
        }
      ];
      description = "Measured speed-to-duty points in ascending speed; a nonzero request below the first point runs at it.";
    };

    kickSeconds = lib.mkOption {
      type = lib.types.str;
      default = "2";
      description = "Seconds at full duty when starting from standstill.";
    };

    failsafePercent = lib.mkOption {
      type = lib.types.int;
      default = 100;
      description = "Duty cycle applied when the controlling daemon exits.";
    };

    failsafeUnits = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Units whose exit should drive the fan to failsafePercent.";
    };

    noSensorMillicelsius = lib.mkOption {
      type = lib.types.int;
      default = 60000;
      description = "Temperature reported when no drivetemp sensor is present.";
    };

    asleepMillicelsius = lib.mkOption {
      type = lib.types.int;
      default = 30000;
      description = "Temperature assumed when every drive is asleep and none has been read yet.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [
      init
      setPwm
      getPwm
      driveTemp
    ];

    systemd.services = lib.mkMerge [
      {
        gpio-pwm-fan-init = {
          description = "Export and configure the GPIO PWM fan channel";
          after = [ "systemd-udev-settle.service" ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = lib.getExe init;
          };
        };
      }
      (lib.genAttrs (map (lib.removeSuffix ".service") cfg.failsafeUnits) (_: {
        after = [ "gpio-pwm-fan-init.service" ];
        requires = [ "gpio-pwm-fan-init.service" ];
        serviceConfig.ExecStopPost = [ "-${lib.getExe setPwm} ${toString failsafeValue}" ];
      }))
    ];
  };
}

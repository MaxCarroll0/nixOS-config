# Interview practice: the interview clock daemon, its hooks and keys, and the weekly problem planner.

{
  config,
  lib,
  pkgs,
  ...
}:

let
  repo = "${config.home.homeDirectory}/Jobs/general";
  firstDay = "2026-11-23";

  interview = pkgs.writers.writePython3Bin "interview" {
    flakeIgnore = [ "E501" ];
  } (builtins.readFile ../pkgs/interview/interview.py);

  emacs = config.programs.emacs.finalPackage;

  script =
    inputs: name:
    pkgs.writeShellApplication {
      name = "interview-${name}";
      runtimeInputs = [
        interview
        emacs
        pkgs.coreutils
        pkgs.jq
        pkgs.libnotify
        pkgs.util-linux
      ]
      ++ inputs;
      runtimeEnv = {
        INTERVIEW_REPO = repo;
        INTERVIEW_EL = "${../pkgs/interview/interview.el}";
      };
      text = builtins.readFile ../pkgs/interview/${name}.sh;
    };

  emacsFrame = script [ ] "emacs-frame";
  emacsClose = script [ ] "emacs-close";
  hook =
    name:
    lib.getExe (
      script [
        emacsFrame
        emacsClose
      ] name
    );

  planWeek = pkgs.writeShellApplication {
    name = "interview-plan-week";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.jq
      interview
    ];
    runtimeEnv = {
      INTERVIEW_REPO = repo;
      PLAN_ACCOUNT = "mjvcarroll@gmail.com";
    };
    text = builtins.readFile ../pkgs/interview/plan-week.sh;
  };

  interviewExe = lib.getExe interview;

  key = name: command: desc: {
    mods = "SUPER";
    key = name;
    owner = "hyprland";
    dispatch = "hl.dsp.exec_cmd(\"${command}\")";
    inherit desc;
    group = "shell";
    checkpoint = false;
  };
in
{
  home.packages = [
    interview
    emacsFrame
  ];

  programs.direnv.config.whitelist.prefix = [ "${repo}/sessions" ];

  local.wm.keys = {
    interview-toggle = key "F5" "${interviewExe} toggle" "pause or resume the interview clock";
    interview-reopen = key "F6" (hook "reopen") "reopen the interview windows";
  };

  local.wm.caelestia.patches = [ ./patches/caelestia-practice.patch ];

  home.activation.caelestiaPracticeEntry = lib.hm.dag.entryAfter [ "caelestiaVpnIcon" ] ''
    f="${config.xdg.configHome}/caelestia/shell.json"
    ${lib.getExe pkgs.jq} '
      .bar.entries = ((.bar.entries // [
        {id: "logo", enabled: true},
        {id: "workspaces", enabled: true},
        {id: "spacer", enabled: true},
        {id: "activeWindow", enabled: true},
        {id: "spacer", enabled: true},
        {id: "tray", enabled: true},
        {id: "clock", enabled: true},
        {id: "statusIcons", enabled: true},
        {id: "power", enabled: true}
      ]) | if any(.id == "practice") then . else map(if .id == "clock" then {id: "practice", enabled: true}, . else . end) end)
    ' "$f" > "$f.tmp"
    mv "$f.tmp" "$f"
  '';

  xdg.configFile."interview/config.json".text = builtins.toJSON {
    inherit repo;
    on_pause = [ (hook "on-pause") ];
    on_resume = [ (hook "on-resume") ];
    on_complete = [ (hook "on-end") ];
    on_start = [ (hook "on-start") ];
    on_close = [ (hook "on-close") ];
    on_abandon = [ (lib.getExe emacsClose) ];
    example = {
      days = [
        "Mon"
        "Thu"
      ];
      from = firstDay;
      coding_minutes = 45;
      required_per_day = 1;
      track_choice = "balanced";
      review_sections = [
        "Mistakes"
        "Further optimisation"
      ];
      context = "LeetCode-style classics climbing curriculum.toml; a prompt is the statement, examples, constraints and signature, with no hints.";
      interviewer = "A friendly, rigorous interviewer: open questions, hints only on request from the hint ladder, never solution code.";
      tracks = [
        {
          name = "ocaml";
          langs = [ "ocaml" ];
          difficulty = "easy-medium";
          progression = "rotate";
          context = "Functional OCaml with immutable data.";
          memory = "Vary the functional techniques exercised.";
          interviewer = "";
        }
        {
          name = "systems";
          langs = [
            "rust"
            "c"
          ];
          difficulty = "easy";
          progression = "in order";
          context = "Beginner syntax ladder, one or two new constructs per problem.";
          memory = "Taught log in progress/taught.toml; prompts show new constructs on toy examples.";
          interviewer = "Tutor the language; algorithm help through the hint ladder.";
        }
      ];
    };
  };

  systemd.user.services.interviewd = {
    Unit = {
      Description = "Interview clock";
      After = [ "graphical-session.target" ];
    };
    Service = {
      ExecStart = "${interviewExe} daemon";
      Restart = "always";
      RestartSec = 2;
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  systemd.user.services.interview-plan-week = {
    Unit = {
      Description = "Plan next week's interview problems with Claude";
      After = [ "network-online.target" ];
      StartLimitIntervalSec = 0;
    };
    Service = {
      Type = "oneshot";
      ExecStart = lib.getExe planWeek;
      Environment = [ "PATH=${config.home.profileDirectory}/bin:/run/current-system/sw/bin" ];
      Restart = "on-failure";
      RestartSec = "30min";
      TimeoutStartSec = "2h";
    };
  };

  systemd.user.timers.interview-plan-week = {
    Unit.Description = "Plan next week's interviews when the weekly usage limit resets (Saturday 16:59)";
    Timer = {
      OnCalendar = "Sat 17:05";
      Persistent = true;
    };
    Install.WantedBy = [ "timers.target" ];
  };
}

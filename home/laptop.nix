# Home for the ThinkPad.

{ ... }:

{
  imports = [
    ./common.nix
    ./downloads-to-nas.nix
    ./interview.nix
    ./ledger-skip-monitor.nix
  ];

  local.downloadsToNas.enable = true;
  local.ledgerSkipMonitor.enable = true;
  local.nasAlerts.enable = true;
  local.wm.enable = true;
}

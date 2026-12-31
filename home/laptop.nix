# Home for the ThinkPad.

{ ... }:

{
  imports = [
    ./common.nix
    ./downloads-to-nas.nix
    ./interview.nix
  ];

  local.downloadsToNas.enable = true;
  local.nasAlerts.enable = true;
  local.wm.enable = true;
}

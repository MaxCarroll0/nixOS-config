# Baseline every tailnet member host gets: tailscale, sshd, NAS and attic clients, exporter.

{
  config,
  lib,
  facts,
  ...
}:

{
  imports = [
    ../server/ssh.nix
    ../server/tailscale.nix
    ../nas/attic-client.nix
    ../nas/client.nix
    ../monitoring
  ];

  networking.hosts.${
    if config.networking.hostName == "pi" then facts.pi.tailscale else facts.pi.serviceAddress
  } = [
    "nas"
    "observatory"
    "grafana"
    "pi.grafana"
    "bookshelf"
    "books"
    "servers"
  ];

  local.nas.attic.client = {
    enable = true;
    publicKey = lib.removeSuffix "\n" (builtins.readFile ../../../keys/attic-public-key);
  };
  local.nas.client.enable = true;

  local.server.ssh = {
    enable = true;
    port = lib.mkDefault 2222;
    allowUsers = [ "max" ];
  };
  local.server.tailscale = {
    enable = true;
    ssh = true;
    authKeySecret = "tailscale-auth-key";
    acceptRoutes = [ "${facts.pi.serviceAddress}/32" ];
  };

  users.users.max.openssh.authorizedKeys.keyFiles = [ ../../../keys/max.pub ];

  local.monitoring = {
    exporter.enable = true;
    smart.enable = true;
    userReadable = true;
    telemetry.journalGateway.enable = true;
  };
}

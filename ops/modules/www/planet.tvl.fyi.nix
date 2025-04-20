{ pkgs, ... }:

{
  imports = [
    ./base.nix
  ];

  config.services.nginx.virtualHosts."planet.tvl.fyi" = {
    enableACME = true;
    forceSSL = true;
    root = "/var/lib/planet/out";
  };
}

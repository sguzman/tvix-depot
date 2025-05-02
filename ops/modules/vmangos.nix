{ config, depot, lib, pkgs, ... }:

{
  options.services.depot.vmangos.enable = lib.mkEnableOption "vmangos - run a vanilla WoW server";

  config = {
    services.mysql = {
      enable = true;
      package = pkgs.mariadb;
    };

    users.users.vmangos = {
      isSystemUser = true;
      group = "vmangos";
      createHome = true;
      home = "/var/lib/vmangos";
    };

    users.groups.vmangos = { };

    systemd.services.vmangos-realmd = {
      description = "realmd - WoW authentication server";
      after = [ "network.target" ];
      wantedBy = [ "multi-user.target" ];

      serviceConfig = {
        ExecStart = "${depot.third_party.vmangos}/bin/realmd -c /var/lib/vmangos/realmd.conf";
        User = "vmangos";
        Group = "vmangos";
      };
    };
  };
}

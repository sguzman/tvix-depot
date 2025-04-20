{ config, depot, lib, pkgs, ... }:

let
  cfg = config.services.depot.planet;
in
{
  options.services.depot.planet = with lib; {
    enable = mkEnableOption "Enable serving planet TVL";
    interval = mkOption {
      default = "hourly";
      type = lib.types.str;
    };
  };

  config = lib.mkIf cfg.enable {
    users.users.planet = {
      isSystemUser = true;
      group = "planet";
      extraGroups = [ "nginx" ];
    };
    users.groups.planet = { };

    # Ensure the directories for planet TVL exists.
    systemd.tmpfiles.rules = [
      "d /var/lib/planet 0755 planet nginx -"
      "d /var/lib/planet/out 0755 planet nginx -"
      "d /var/lib/planet/feeds 0755 planet nginx -"
    ];

    systemd.services.generate-planet = {
      description = "Planet TVL - fetch feeds & generate index";

      serviceConfig = {
        User = "planet";
        Group = "nginx";
        ExecStart = "${depot.web.planet-tvl {
          out_dir = "/var/lib/planet/out";
          feed_dir = "/var/lib/planet/feeds";
        }}";
      };
    };

    systemd.timers.generate-planet = {
      wantedBy = [ "multi-user.target" ];
      timerConfig.OnCalendar = cfg.interval;
    };
  };
}

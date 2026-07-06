{ config, depot, lib, pkgs, ... }:

let
  cfg = config.services.depot.planet;
  planet_dir = "/var/lib/planet";
  feed_dir = "${planet_dir}/feeds";
  out_dir = "${planet_dir}/out";
  planet-tvl-config = depot.web.planet-tvl-config {
    inherit feed_dir out_dir;
  };
  planet-mars = "${depot.web.planet-mars}/bin/planet-mars";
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
      "d ${planet_dir} 0755 planet nginx -"
      "d ${out_dir} 0755 planet nginx -"
      "d ${feed_dir} 0755 planet nginx -"
    ];

    systemd.services.generate-planet = {
      description = "Planet TVL - fetch feeds & generate index";

      serviceConfig = {
        User = "planet";
        Group = "nginx";
        ExecStart = "${planet-mars} -c ${planet-tvl-config}";
      };
    };

    systemd.timers.generate-planet = {
      wantedBy = [ "multi-user.target" ];
      timerConfig.OnCalendar = cfg.interval;
    };

    system.activationScripts.planet = {
      supportsDryActivation = true;
      text = ''
        cp -f ${depot.web.planet-mars.src}/planet.css ${out_dir}
        cp -f ${depot.web.tvl.logo.pastelRainbow} ${out_dir}/logo.svg
        ${planet-mars} -c ${planet-tvl-config} --no-fetch
        chown -R planet:nginx ${out_dir}
      '';
    };
  };
}

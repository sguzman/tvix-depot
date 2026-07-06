{ pkgs, depot, ... }:

let
  inherit (depot.users.sterni.nix.html)
    __findFile
    ;
in

{
  imports = [
    ./nginx.nix
  ];

  config = {
    services.nginx.virtualHosts."sterni.lv" = {
      enableACME = true;
      forceSSL = true;
      root = depot.users.sterni.nix.build.website "sterni.lv" { } {
        "index.html" = { ... }: pkgs.writeText "index.html" (
          <html> { } [
            (<head> { } [
              (<meta> { charset = "utf-8"; } null)
              (<title> { } "no thoughts")
            ])
            (<body> { } "🦩")
          ]
        );

        "robots.txt" = { ... }: pkgs.writeText "robots.txt" ''
          User-agent: *
          Disallow: /tmp
        '';
      };
      # TODO(sterni): tmp.sterni.lv
      locations."/tmp/".root = toString /srv/http;
    };
  };
}

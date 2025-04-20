{ depot, pkgs, ... }:

{ out_dir, feed_dir }:

let
  mkFeed = url: {
    inherit url;
  };

  config = pkgs.writers.writeTOML "planet-tvl.toml" {
    bot_name = "Planet TVL";
    from = "planet@tvl.fyi";
    templates_dir = depot.web.planet-mars.templates;
    max_entries = 15;

    inherit feed_dir out_dir;

    feeds = [
      (mkFeed "https://marcus.means.no/index.xml")
      (mkFeed "https://tazj.in/feed.atom")
      (mkFeed "https://blog.ericv.me/atom.xml")
      (mkFeed "https://fzakaria.com/feed.xml")
      (mkFeed "https://tech.j4m3s.eu/index.xml")
      (mkFeed "https://ghuntley.com/rss/")
      (mkFeed "https://elis.nu/blog/index.xml")
      (mkFeed "https://andreas.rammhold.de/index.xml")
      (mkFeed "https://leahneukirchen.org/blog/index.atom")
      (mkFeed "https://blog.benjojo.co.uk/rss.xml")
      (mkFeed "https://eta.st/feed.xml")
      (mkFeed "https://tvl.fyi/feed.atom")
      (mkFeed "https://blog.koch.ro/feed.xml")
    ];
  };
in
pkgs.writeShellScriptBin "generate-planet" ''
  cp -f ${depot.web.planet-mars.src}/planet.css ${out_dir}
  cp -f ${depot.web.tvl.logo.pastelRainbow} ${out_dir}/logo.svg
  ${depot.web.planet-mars}/bin/planet-mars -c ${config}
''

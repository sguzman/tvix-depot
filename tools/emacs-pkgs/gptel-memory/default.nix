{ depot, ... }:

depot.tools.emacs-pkgs.buildEmacsPackage rec {
  pname = "gptel-memory";
  version = "1.0";
  src = ./gptel-memory.el;
  externalRequires = epkgs: [ epkgs.gptel ];
}

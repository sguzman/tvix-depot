{ pkgs, ... }:

let
  pypkgs = pkgs.python3Packages;
in
pkgs.python3Packages.buildPythonApplication {
  pname = "main";
  src = ./.;
  version = "0.0.1";
  pyproject = true;
  build-system = [ pypkgs.setuptools ];
  dependencies = with pypkgs; [
    flask
    requests
  ];
}

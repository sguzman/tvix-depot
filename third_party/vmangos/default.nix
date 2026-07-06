# WoW 1.12 server emulator.
{ pkgs, ... }:

let
  inherit (pkgs) ace cmake mariadb-connector-c stdenv readline tbb writeShellScriptBin;
  luaSrc = with pkgs; srcOnly lua5_4;
  version = "e1b930a9";
in
stdenv.mkDerivation {
  name = "vmangos";
  inherit version;
  enableParallelBuilding = true;

  # use patchset with Lua support
  src = pkgs.fetchFromGitHub {
    owner = "Eluna-Ports";
    repo = "Eluna-VMaNGOS";
    rev = "e1b930a944b3ebbf00543c95f12cbb1d5db2c130";
    hash = "sha256:0lq3q4f2f2slspcqlsiwpqzziwh41ab4nk49zxhp48lsqfdd40ja";
    fetchSubmodules = true;
  };

  nativeBuildInputs = [
    cmake

    # fake "git" which will print the version hash we want
    (writeShellScriptBin "git" ''
      echo '${version}'
    '')
  ];

  buildInputs = [
    ace
    tbb
    mariadb-connector-c
    readline
  ];

  cmakeFlags = [
    "-DMYSQL_CONFIG_PREFER_PATH=${mariadb-connector-c}/bin"
    "-DMYSQL_ADD_INCLUDE_PATH=${mariadb-connector-c.dev}/include/mysql"
    "-DBUILD_FOR_HOST_CPU=OFF"
    "-DSUPPORTED_CLIENT_BUILD=5875"
    "-DUSE_EXTRACTORS=1"
    "-DDEBUG=0"
    "-DLUA_VERSION=lua54"
    "-DFETCHCONTENT_SOURCE_DIR_LUA54=${luaSrc}"
  ];
}

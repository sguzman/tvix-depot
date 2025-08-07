{ depot, pkgs, lib, ... }:

let
  # get the email address of a depot user from //ops/users
  findEmail = user:
    let
      res = builtins.filter ({ username, ... }: username == user) depot.ops.users;
      len = builtins.length res;
    in
    if len == 1
    then (builtins.head res).email
    else builtins.throw "findEmail: got ${toString len} results instead of 1";
in
pkgs.runCommandNoCC "dot-time-man-pages"
{
  nativeBuildInputs = [
    pkgs.buildPackages.installShellFiles
    pkgs.buildPackages.mandoc
  ];
} ''
  manPage="./dot-time.7"
  cp --reflink=auto "${
    pkgs.replaceVars ./dot-time.7 (lib.genAttrs [ "sterni" "edef" ] findEmail)
  }" "$manPage"

  mandoc -T lint -W warning "$manPage"

  installManPage "$manPage"
  compressManPages "$out"
''

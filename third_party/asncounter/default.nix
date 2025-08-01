# TODO(sterni): upstream into nixpkgs
{ pkgs, lib, ... }:

let
  inherit (pkgs.python3.pkgs)
    buildPythonPackage
    setuptools
    setuptools-scm
    pyasn
    manhole
    netaddr
    scapy
    prometheus_client
    pytestCheckHook
    ;

  inherit (pkgs)
    fetchFromGitLab
    pandoc
    installShellFiles
    ;
in

buildPythonPackage rec {
  pname = "asncounter";
  version = "0.5.0";

  src = fetchFromGitLab {
    owner = "anarcat";
    repo = "asncounter";
    tag = version;
    hash = "sha256-aFnxPc1qLIBzN3fKaGhcqF4z1TIToeSONJd0VgaMchQ=";
  };

  pyproject = true;
  build-system = [
    setuptools
    setuptools-scm
  ];

  nativeBuildInputs = [
    pandoc
    installShellFiles
  ];

  dependencies = [
    pyasn
  ];

  # TODO(sterni): add overridable switch
  optional-dependencies.full = [
    manhole
    netaddr
    scapy
    prometheus_client
  ];

  # see debian/rules
  postInstall = ''
    pandoc --standalone --to man asncounter.1.md > asncounter.1
    installManPage asncounter.1
  '';

  doCheck = true;
  checkInputs = optional-dependencies.full;
  nativeCheckInputs = [ pytestCheckHook ];

  meta = {
    description = "Count the number of hits per autonomous system number (ASN) and related network blocks";
    homepage = "https://gitlab.com/anarcat/asncounter";
    changelog = "https://gitlab.com/anarcat/asncounter/-/blob/${version}/debian/changelog?ref_type=tags";
    license = lib.licenses.agpl3Plus;
    maintainers = [ lib.maintainers.sternenseemann ];
  };
}

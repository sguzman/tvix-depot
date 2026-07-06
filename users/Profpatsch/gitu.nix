{ depot, pkgs, lib, ... }:

let
  inherit
    (pkgs)
    lib
    rustPlatform
    fetchFromGitHub
    pkg-config
    libgit2
    openssl
    zlib
    git;
in
rustPlatform.buildRustPackage rec {
  pname = "gitu";
  version = "0.31.0";

  src = pkgs.fetchFromGitHub {
    owner = "Profpatsch";
    repo = "gitu";
    rev = "bcfa73fb4ad8aa0123d099bd66c77bc8daeb9ddd";
    hash = "sha256-y68RyaxNgiNX+ETwqoP9Gopyy0QRZr7BAiaL2cJrdvY=";
  };

  cargoHash = "sha256-r0ccEi81Znjhod87Ax5yBlKXEVT44kN4wr3HzMqyezo=";
  doCheck = false;

  nativeBuildInputs = [
    pkg-config
  ];

  buildInputs = [
    libgit2
    openssl
    zlib
  ];

  nativeCheckInputs = [
    git
  ];


  meta = with lib; {
    description = "TUI Git client inspired by Magit";
    homepage = "https://github.com/altsem/gitu";
    changelog = "https://github.com/altsem/gitu/blob/${src.rev}/CHANGELOG.md";
    license = licenses.mit;
    maintainers = with maintainers; [ evanrichter ];
    mainProgram = "gitu";
  };
}

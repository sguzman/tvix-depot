# Nix helpers for projects under //tvix
{ pkgs, lib, depot, ... }:

let
  # Load the crate2nix crate tree.
  crates = pkgs.callPackage ./Cargo.nix {
    defaultCrateOverrides = depot.tvix.utils.defaultCrateOverridesForPkgs pkgs;
  };

  # Cargo dependencies to be used with nixpkgs rustPlatform functions.
  cargoDeps = pkgs.rustPlatform.importCargoLock {
    lockFile = ./Cargo.lock;
    # Extract the hashes from `crates` / Cargo.nix, we already get them from cargo2nix.
    # This returns an attribute set containing "${crateName}-${version}" as key,
    # and the outputHash as value.
    outputHashes = builtins.listToAttrs
      (map
        (k:
          (lib.nameValuePair "${crates.internal.crates.${k}.crateName}-${crates.internal.crates.${k}.version}" crates.internal.crates.${k}.src.outputHash)
        ) [
        "wu-manber"
      ]);
  };

  # The cleaned sources.
  src = depot.third_party.gitignoreSource ./.;

  # Target containing *all* tvix proto files.
  # Useful for workspace-wide cargo invocations (doc, clippy)
  protos = pkgs.symlinkJoin {
    name = "tvix-all-protos";
    paths = [
      depot.tvix.build.protos.protos
      depot.tvix.castore.protos.protos
      depot.tvix.store.protos.protos
    ];
  };

  # Maximum crate limit as of 2025-05-06. Should be reduced whenever there is an
  # opportunity.
  crateLimit = 9 /* tvix crates */ + 507 /* dependencies */;
in
{
  inherit crates protos;

  # Provide the Tvix logo in both .webp and .png format.
  logo = pkgs.runCommand "logo"
    {
      nativeBuildInputs = [ pkgs.imagemagick ];
    } ''
    mkdir -p $out
    cp ${./logo.webp} $out/logo.webp
    convert $out/logo.webp $out/logo.png
  '';

  # Provide a shell for the combined dependencies of all Tvix Rust
  # projects. Note that as this is manually maintained it may be
  # lacking something, but it is required for some people's workflows.
  #
  # This shell can be entered with e.g. `mg shell //tvix:shell`.
  # This is a separate file, so it can be used individually in the tvix josh
  # workspace too.
  shell = (import ./shell.nix { inherit pkgs; });

  # Build the Rust documentation for publishing on docs.tvix.dev.
  rust-docs = pkgs.stdenv.mkDerivation {
    inherit cargoDeps src;
    name = "tvix-rust-docs";
    PROTO_ROOT = protos;
    TVIX_BUILD_SANDBOX_SHELL = "/homeless-shelter";

    nativeBuildInputs = with pkgs; [
      cargo
      pkg-config
      protobuf
      rustc
      rustPlatform.cargoSetupHook
    ];

    buildInputs = [
      pkgs.fuse
    ] ++ lib.optional pkgs.stdenv.isDarwin pkgs.libiconv;

    buildPhase = ''
      cargo doc --document-private-items
      mv target/doc $out
    '';
  };

  # Run cargo clippy. We run it with -Dwarnings, so warnings cause a nonzero
  # exit code.
  clippy = pkgs.stdenv.mkDerivation {
    inherit cargoDeps src;
    name = "tvix-clippy";
    PROTO_ROOT = protos;
    TVIX_BUILD_SANDBOX_SHELL = "/homeless-shelter";

    buildInputs = [
      pkgs.fuse
    ];
    nativeBuildInputs = with pkgs; [
      cargo
      clippy
      pkg-config
      protobuf
      rustc
      rustPlatform.cargoSetupHook
    ];

    buildPhase = "cargo clippy --tests --all-features --benches --examples -- -Dwarnings | tee $out";
  };

  crate2nix-check =
    let
      crate2nix-check = depot.tvix.utils.mkCrate2nixCheck ./Cargo.nix;
    in
    crate2nix-check.command.overrideAttrs {
      meta.ci.extraSteps = {
        inherit crate2nix-check;
      };
    };

  # Tvix has grown a very large dependency closure, which we need to do
  # something about. For the time being, we prevent it from growing larger.
  checkDependencyCount = pkgs.runCommand "check-deps-count" { } ''
    grep '^name =' ${./Cargo.lock} | awk -v max=${toString crateLimit} '
      NR > max {
        print "\033[31mError: Change adds additional Tvix dependencies!\033[0m\n" > "/dev/stderr"
        print "Increasing the total number of dependencies is not allowed." > "/dev/stderr"
        print "To add a new dependency, refactor to remove an existing one first." > "/dev/stderr"
        print "Ask in #tvl if you have questions about this.\n" > "/dev/stderr"
        exit 1
      }
    '


    grep '^name =' ${./Cargo.lock} | awk -v max=${toString crateLimit} '
        BEGIN { count = 0 }
        { count++ }
        END {
          if (count < max) {
            print "\033[31mError: Please lower Tvix dependency limit!\033[0m\n" > "/dev/stderr"
            print "This change removes Tvix dependencies. Great work!" > "/dev/stderr"
            print "However: We want to avoid regressions in the dependency closure." > "/dev/stderr"
            print "Please update //tvix/default.nix and set"
            print "\tcrateLimit = " count ";\n" > "/dev/stderr"
            exit 1
          }
        }
    '

    touch $out
  '';

  meta.ci.targets = [
    "clippy"
    "shell"
    "shell-integration"
    "rust-docs"
    "crate2nix-check"
    "checkDependencyCount"
  ];

  utils = import ./utils.nix { inherit pkgs lib depot; };
}

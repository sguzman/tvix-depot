{ depot, ... }:

# Module for convenience / backwards compatibility, see ./default.nix

{
  imports = depot.ops.modules.defaultImports;
}

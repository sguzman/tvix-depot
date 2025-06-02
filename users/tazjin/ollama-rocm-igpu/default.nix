# Patched ollama which works with AMD iGPUs.
#
# Upstream: https://github.com/ollama/ollama/pull/6282/
{ pkgs, ... }:

pkgs.ollama-rocm.overrideAttrs (prev: {
  patches = prev.patches or [ ] ++ [
    (pkgs.fetchpatch {
      name = "ollama-amd-igpu.patch";
      url = "https://patch-diff.githubusercontent.com/raw/ollama/ollama/pull/6282.patch";
      sha256 = "sha256:0kd7zf1dzriwy1lw3gbmi0f3mqkfllvqppymy1npddl881l89dxh";
    })
  ];
})

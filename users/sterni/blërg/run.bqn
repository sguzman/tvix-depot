# SPDX-FileCopyrightText: Copyright © 2024-2025 sterni
# SPDX-License-Identifier: GPL-3.0-only
#
# Wrappers and supplemental utilities for •SH allowing for interacting with
# shell centric interfaces. Also implements an encoding for execline scripts
# in BQN lists.

⟨Lines, nl⟩ ← •Import "string.bqn"

Chomp ← {⟨nl⟩≡¯1↑𝕩? ¯1↓𝕩; 𝕩}

Run ⇐ {
  𝕊 𝕩: 1 𝕊 𝕩;
  doChomp 𝕊 cmd:
  exit‿stdout‿stderr ← •SH cmd
  exit∾Chomp⍟doChomp¨ stdout‿stderr
}

R ⇐ {𝕊 exit‿stdout‿stderr: stderr!0=exit ⋄ stdout}∘Run
LR ⇐ Lines∘R

# see execline-block(7)
Execline ⇐ ∾ {
  # Not a string nor any other list
  𝕩: 0≠•Type𝕩? ⋈•Fmt 𝕩;
  # List, but not a string (i.e. block)
  𝕩: 2≠•Type⊑𝕩? ⟨""⟩∾˜∾(' '⊸∾¨ 𝕊)¨𝕩;
  # String (i.e. arg)
  ⋈𝕩
}¨

GetEnv ⇐ {R "importas"‿"env"‿𝕩‿"printf"‿"%s"‿"$env"}

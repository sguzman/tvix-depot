# SPDX-FileCopyrightText: Copyright © 2024-2025 sterni
# SPDX-License-Identifier: GPL-3.0-only

ParseInt ⇐ {
  # Support ¯ for symmetry with BQN •Fmt etc.
  ∧´"-¯"∊˜1↑𝕩? -𝕨 𝕊 1↓𝕩;
  # ty leah2
  (𝕨⊸×+⊣)´ ⌽'0'-˜𝕩
}
ParseDec ⇐ 10⊸ParseInt

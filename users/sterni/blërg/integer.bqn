# SPDX-FileCopyrightText: Copyright © 2024-2025 sterni
# SPDX-License-Identifier: GPL-3.0-only

ParseInt ⇐ {
  # Support ¯ for symmetry with BQN •Fmt etc.
  𝕨 𝕊 𝕩: ∧´"-¯"∊˜1↑𝕩? -𝕨 𝕊 1↓𝕩;
  # Default case: base 10, for bigger bases, ASCII won't line up with notation
  10 𝕊 𝕩;
  # ty leah2
  (𝕨⊸×+⊣)´ ⌽'0'-˜𝕩
}

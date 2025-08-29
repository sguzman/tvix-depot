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

FmtInt ⇐ {
  # Use -, for BQN syntax just use •Fmt
  𝕨 𝕊 𝕩: 𝕩<0? "-"∾𝕨𝕊|𝕩;
  # Default: base 10, as with ParseInt, > 10 won't work
  10 𝕊 𝕩;
  '0'+𝕨|⌊𝕩÷𝕨⋆⌽↕1⌈⌈•math.Log10 𝕩
}

# Truncate towards zero
Tr ⇐ ⌊∘|××
# Remainder, counterpart to division truncated towards zero
Rem ⇐ ×∘⊢×|○|
# Division truncated towards zero ⋈ Remainder
QuotRem ⇐ {⟨Tr 𝕨÷𝕩,𝕨 Rem˜𝕩⟩}

# Convert number 𝕩 into an array representation of a mixed radix number
# according to 𝕨, i.e. APL ⊤.
ToMixedRadix ⇐ {(⊑⌽)¨ (<𝕩‿0)⊸((⊑⊸QuotRem)`)⌾⌽ 𝕨}

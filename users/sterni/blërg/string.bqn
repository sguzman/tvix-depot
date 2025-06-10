# SPDX-FileCopyrightText: Copyright © 2024-2025 sterni
# SPDX-License-Identifier: GPL-3.0-only
#
# blërg's string utilities

_join ⇐ {(∾⟜(𝕗⊸∾))´𝕩;𝕨∾𝕗∾𝕩}

DropPrefix ⇐ {(≠𝕨)↓⍟(𝕨⊸≡ (≠𝕨)⊸↑) 𝕩}
StripLeft ⇐ (¬ ∧`∘=)/⊢
StripRight ⇐ ⌽ StripLeft⟜⌽

AsciiDown ⇐ ⊢ - ('A'-'a')⊸×⟜('A'⊸≤∧≤⟜'Z')

nl ⇐ @+10
SplitChar ⇐ (= (¯1˙⍟⊣)¨ +`∘=)⊔⊢
Lines ⇐ nl⊸SplitChar

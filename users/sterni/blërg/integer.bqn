# SPDX-FileCopyrightText: Copyright © 2024-2025 sterni
# SPDX-License-Identifier: GPL-3.0-only

ParsePosInt ⇐ {(𝕨⊸×+⊣)´ ⌽'0'-˜𝕩} # ty leah2
ParsePosDec ⇐ 10⊸ParsePosInt

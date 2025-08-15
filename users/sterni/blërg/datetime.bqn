# SPDX-FileCopyrightText: Copyright © 2024-2025 sterni
# SPDX-License-Identifier: GPL-3.0-only
#
# Unnamed Date & Time Library
#
# Proleptic Gregorian Calendar and Astronomical Year Numbering

⟨_join⟩ ⇐ •Import "string.bqn"
⟨Rem,QuotRem,Tr,ToMixedRadix⟩ ⇐ •Import "integer.bqn"

YearDays ← {((0⊸<+×⟜365)𝕩)+´Tr 4‿(-100)‿400÷˜𝕩-1}
daySecs ← 60×60×24
epochDelta ← daySecs×YearDays 1970

IsDiv ← 0⊸=∘|
IsLeap ← 4⊸IsDiv ∧ (400⊸IsDiv ∨ (¬ 100⊸IsDiv))
MonthLengths ← {31‿(28+IsLeap 𝕩)‿31‿30‿31‿30‿31‿31‿30‿31‿30‿31}

FromUnix ⇐ {
  days‿hour‿minute‿second ← ∞‿24‿60‿60 ToMixedRadix epochDelta+𝕩

  repeating ← ⟨ 4⋈YearDays 4, 100⋈(YearDays 200)-YearDays 100, 400⋈YearDays 400 ⟩
  # TODO(sterni): figure out why days-1
  year ← +´Tr 365‿1÷˜(days-1)‿0 {r‿s 𝕊 yy‿yd:(yd Rem r)∾s+yy×Tr r÷yd}˜´ repeating
  daysInYear ← days-YearDays year

  ml ← MonthLengths year
  month ← 1+daysInYear  ⊑∘/∘< +`ml
  day ← 1+daysInYear-+´(month-1)↑ml

  year‿month‿day‿hour‿minute‿second ⇐
}

ToUnix ⇐ {
  days ← (YearDays 𝕩.year)+(+´(𝕩.month-1)↑MonthLengths 𝕩.year)+𝕩.day-1
  epochDelta-˜+´daySecs‿3600‿60‿1×days‿𝕩.hour‿𝕩.minute‿𝕩.second
}

# Format (10⋆𝕨)|𝕩 with leading 0 so the result aways has 𝕨 digits
FmtDigits ← {'0'+⌽⌊10|𝕩÷10⋆↕𝕨}

ToIso8601Date ← {"-" _join 4‿2‿2 FmtDigits¨ 𝕩.year‿𝕩.month‿𝕩.day}
ToIso8601Time ← {":" _join 2⊸FmtDigits¨ 𝕩.hour‿𝕩.minute‿𝕩.second}
ToRfc3339 ⇐ {"Z"∾˜ "T" _join (ToIso8601Date ⋈ ToIso8601Time) 𝕩}

# exposed for test suite
⟨YearDays,epochDelta,IsLeap⟩ ⇐

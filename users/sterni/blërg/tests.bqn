# SPDX-FileCopyrightText: Copyright © 2025 sterni
# SPDX-License-Identifier: GPL-3.0-only

# datetime.bqn

date ⇐ •Import "datetime.bqn"

AssertMatches ← {((•Repr 𝕨)∾"≢"∾•Repr 𝕩)!𝕨≡𝕩}

!∘date.IsLeap¨ ⟨400, 2000, 2016, 2024, 2032⟩
!∘¬∘date.IsLeap¨ ⟨100, 300, 1000, 1999, 2007⟩

! date.epochDelta=62167219200
! 146097=date.YearDays 400

⟨R⟩ ← •Import "run.bqn"
⟨FmtInt⟩ ← •Import "integer.bqn"
{𝕊 t:
  •Show 𝕩
  d ← date.FromUnix t
  t AssertMatches date.ToUnix d

  expRfc3339 ← R "date"‿"--utc"‿"+%Y-%m-%dT%H:%M:%SZ"‿("--date=@"∾FmtInt t)
  expRfc3339 AssertMatches date.ToRfc3339 d
}¨ ⥊1‿¯1×⌜0∾1000 •rand.Range ¯1+2⋆53

# integer.bqn

⟨ParseInt,QuotRem,Tr,ToMixedRadix⟩ ⇐ •Import "integer.bqn"

! ((ParseInt •Fmt)¨ ≡ ⊢) (-∾⊢) 1000 •rand.Range 4294967296
! ((ParseInt FmtInt)¨ ≡ ⊢) (-∾⊢) 1000 •rand.Range 4294967296
! 493‿420≡8⊸ParseInt¨ "0755"‿"644"
! "755"‿"644"≡8⊸FmtInt¨ 493‿420

!  1=Tr  1.8
! ¯1=Tr ¯1.6

! 8‿1≡25 QuotRem 3
! 3‿0≡21 QuotRem 7
! ¯1‿¯2≡¯5 QuotRem 3

! 2‿5‿12‿23≡∞‿24‿60‿60 ToMixedRadix 191543
! (-2‿5‿12‿23)≡∞‿24‿60‿60 ToMixedRadix ¯191543

# string.bqn

⟨DropPrefix⟩ ← •Import "string.bqn"

! "o"≡"fo" DropPrefix "foo"
! ∧´"lol"‿""‿"bogus"‿"foobar"‿"b"‿"o"‿"oo"‿"Foo"‿"fOo" (⊢≡DropPrefix)¨ <"foo"

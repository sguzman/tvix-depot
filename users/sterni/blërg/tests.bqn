# SPDX-FileCopyrightText: Copyright © 2025 sterni
# SPDX-License-Identifier: GPL-3.0-only

# integer.bqn

⟨ParseInt⟩ ⇐ •Import "integer.bqn"

! ((ParseInt •Fmt)¨ ≡ ⊢) (-∾⊢) 1000 •rand.Range 4294967296
! 493‿420≡8⊸ParseInt¨ "0755"‿"644"

# string.bqn

⟨DropPrefix⟩ ← •Import "string.bqn"

! "o"≡"fo" DropPrefix "foo"
! ∧´"lol"‿""‿"bogus"‿"foobar"‿"b"‿"o"‿"oo"‿"Foo"‿"fOo" (⊢≡DropPrefix)¨ <"foo"

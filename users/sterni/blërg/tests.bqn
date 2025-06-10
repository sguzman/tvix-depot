⟨ParsePosInt⟩ ⇐ •Import "integer.bqn"

! ((10⊸ParsePosInt •Fmt)¨ ≡ ⊢) 1000 •rand.Range 4294967296

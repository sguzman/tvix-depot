⟨ParseInt⟩ ⇐ •Import "integer.bqn"

! ((10⊸ParseInt •Fmt)¨ ≡ ⊢) (-∾⊢) 1000 •rand.Range 4294967296

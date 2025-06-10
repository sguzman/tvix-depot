⟨ParseInt⟩ ⇐ •Import "integer.bqn"

! ((ParseInt •Fmt)¨ ≡ ⊢) (-∾⊢) 1000 •rand.Range 4294967296
! 493‿420≡8⊸ParseInt¨ "0755"‿"644"

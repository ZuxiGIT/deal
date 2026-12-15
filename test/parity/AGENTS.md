# Parity

`lexer/`, `parser/`, and `checker/` contain standalone dump fixtures and goldens.
Keep dump comparisons exact. The JVM compiler is the authority for the goldens.

Use the v1.6 host tests in `arkts/` for full project compilation comparisons:
compare exit status, structured diagnostics, and JavaScript artifacts (including
source maps) against the JVM compiler. Keep runtime execution checks separate.

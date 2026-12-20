# Alexandria Document Format v1.0 (W3C XML Schema 1.0)
#
# Core design principles:
# - Narrative-first semantic XML with stable node IDs for future annotations and CRDT work.
# - No arbitrary scripts, inline event handlers, raw HTML, or external entity expansion.
# - Every major block supports an optional stable `id` (recommended; server assigns deterministic IDs if omitted).

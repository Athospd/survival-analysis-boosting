# Phase A Step 6 (not yet implemented): per-horizon binary datasets.
# Built from the TRAINING view only (censored at train_cutoff = 48).
# variant: "exclude" (drop prepaid/censored-before-h loans) or
#          "code0"   (label them non-default)
# Loans reaching contract maturity before h are always coded 0.

make_binary_labels <- function(data, params, horizon, variant = c("exclude", "code0")) {
  variant <- match.arg(variant)
  stop(
    "Phase A Step 6 not yet implemented: make_binary_labels(horizon = ",
    horizon, ", variant = \"", variant, "\")",
    call. = FALSE
  )
}

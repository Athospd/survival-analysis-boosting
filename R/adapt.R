# Phase A Step 3 (not yet implemented): dataset adapter.
# Simulated output -> fixed internal schema
# (loan_id, origination_date, first_due_date, installments, event_time,
# event_status, features..., oracle S(h|x)), emitting BOTH views:
#   training view    -- censored at train_cutoff (48); the only view
#                       models/tuning may touch
#   evaluation view  -- observed to obs_end_date (84); metrics only
# Stage 2 (real Lending Club data) reuses this schema via its own adapter.

adapt_simulated <- function(simulated, params) {
  stop("Phase A Step 3 not yet implemented: adapt_simulated()", call. = FALSE)
}

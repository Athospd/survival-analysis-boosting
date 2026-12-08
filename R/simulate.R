# Phase A Step 2 (not yet implemented): simulation generator.
# Business params per loan + Weibull baseline hazard x exp(linear +
# business-interaction term) + independent prepayment draw + 48-month
# origination spread. Must retain latent uncensored event/prepay times
# so the training view (censored at 48) and evaluation view (observed
# to 84) can both be derived downstream without leakage.

simulate_loans <- function(scenario, params) {
  stop(
    "Phase A Step 2 not yet implemented: simulate_loans() ",
    "(scenario: ", scenario$scenario_id, ")",
    call. = FALSE
  )
}

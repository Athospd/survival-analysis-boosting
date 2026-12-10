# Phase A Step 3: dataset adapter.
#
# Simulated output (latent, calendar-uncensored) -> fixed internal
# schema, in TWO views derived by applying a calendar cap:
#   training view    capped at train_cutoff (48): the only view models
#                    and tuning may touch
#   evaluation view  capped at obs_end_date (84): metrics/grading only
# For a loan originated in month m the follow-up cap is
# floor(calendar_end - m - grace_days/30) months (issue #2: the event
# clock starts at first due date, origination + grace, so follow-up is
# grace-adjusted). Outcomes after the cap are masked as
# "censored" at the cap -- the training view therefore never reveals
# a post-48 default/prepayment/maturity. (Month-48 originations have
# 0 training follow-up: event_time 0, status "censored"; they are
# test-cohort only and never enter fitting.)
#
# event_status distinguishes, within a view:
#   default  -- latent default observed within the cap (the event)
#   prepaid  -- latent early prepayment observed within the cap
#   matured  -- completed installments within the cap
#   censored -- latent outcome after the cap (masked by calendar)
# event_indicator is 1 only for an observed default (XGBoost
# survival-label sign encoding and event encoding both derive from it).
#
# Oracle columns oracle_S_<h> = S(h|x) under the true Weibull DGP are
# identical in both views (they are a Phase A metrics reference, never
# a feature). DGP-internal columns (latent_*, lp_*, raw continuous
# times, prepayment_rate, Weibull params) are dropped here and must
# never reach the modelling features. Stage 2 (real data) reuses this
# schema via its own adapter; scenario provenance columns are the only
# simulation-specific extras.

adapt_view <- function(simulated, params, view = c("training", "evaluation")) {
  view <- match.arg(view)
  if (length(unique(simulated$scenario_id)) != 1L) {
    stop("adapt_view() expects a single scenario branch", call. = FALSE)
  }
  calendar_end <- if (view == "training") params$train_cutoff else params$obs_end_date

  # Follow-up measured in the event clock's time origin (first due
  # date = origination + grace_days), not from origination month:
  # grace-adjusted, floored to whole months, clipped at 0 (issue #2).
  followup_months <- pmax(
    0L,
    floor(calendar_end - simulated$origination_month - simulated$grace_days / 30)
  )
  observed_status <- ifelse(
    simulated$outcome_time_latent <= followup_months,
    simulated$outcome_status_latent,
    "censored"
  )
  observed_time <- pmin(simulated$outcome_time_latent, followup_months)

  # No-leakage invariant, checked against the latent times before they
  # are dropped: nothing observed beyond the calendar cap, and every
  # non-censored outcome really occurred within it.
  if (any(observed_time > followup_months) ||
      any(observed_status != "censored" &
          simulated$outcome_time_latent > followup_months)) {
    stop("adapter leakage: observed outcome beyond calendar cap (view = ", view, ")",
         call. = FALSE)
  }
  # Same invariant against the latent calendar completion date of the
  # outcome: origination_month + grace (first-due offset) + latent
  # event months must lie within the calendar cap for observed rows.
  outcome_calendar <- simulated$origination_month +
    simulated$grace_days / 30 + simulated$outcome_time_latent
  if (any(observed_status != "censored" & outcome_calendar > calendar_end)) {
    stop("adapter leakage: observed outcome completes after calendar cap ",
         "(view = ", view, ")", call. = FALSE)
  }

  oracle <- lapply(params$horizons, function(h) {
    exp(-(h / simulated$weibull_scale)^simulated$weibull_shape *
          exp(simulated$linear_predictor))
  })
  names(oracle) <- paste0("oracle_S_", params$horizons)

  adapted <- data.frame(
    scenario_id = simulated$scenario_id,
    censoring_rate = simulated$censoring_rate,
    nonlinearity_level = simulated$nonlinearity_level,
    loan_id = simulated$loan_id,
    origination_date = simulated$origination_date,
    first_due_date = simulated$first_due_date,
    origination_month = simulated$origination_month,
    installments = simulated$installments,
    event_time = observed_time,
    event_status = observed_status,
    event_indicator = as.integer(observed_status == "default"),
    amount_limit = simulated$amount_limit,
    amount_lend = simulated$amount_lend,
    utilization_ratio = simulated$utilization_ratio,
    bureau_score = simulated$bureau_score,
    int_rate = simulated$int_rate,
    credit_card_spend = simulated$credit_card_spend,
    grace_days = simulated$grace_days,
    observation_end = calendar_end,
    followup_months = followup_months,
    stringsAsFactors = FALSE
  )
  for (nm in names(oracle)) adapted[[nm]] <- oracle[[nm]]

  validate_adapted(adapted, params, view)
  adapted
}

adapt_simulated <- function(simulated, params) {
  list(
    training = adapt_view(simulated, params, "training"),
    evaluation = adapt_view(simulated, params, "evaluation")
  )
}

validate_adapted <- function(adapted, params, view = c("training", "evaluation")) {
  view <- match.arg(view)
  calendar_end <- if (view == "training") params$train_cutoff else params$obs_end_date
  fail <- function(fmt, ...) {
    stop(sprintf(fmt, ...), call. = FALSE)
  }
  where <- sprintf("adapted %s view, scenario %s", view, adapted$scenario_id[1])

  expected_cols <- c(
    "scenario_id", "censoring_rate", "nonlinearity_level", "loan_id",
    "origination_date", "first_due_date", "origination_month",
    "installments", "event_time", "event_status", "event_indicator",
    "amount_limit", "amount_lend", "utilization_ratio", "bureau_score",
    "int_rate", "credit_card_spend", "grace_days",
    "observation_end", "followup_months",
    paste0("oracle_S_", params$horizons)
  )
  if (!setequal(colnames(adapted), expected_cols)) {
    fail("%s: schema mismatch (missing: %s; unexpected: %s)", where,
         paste(setdiff(expected_cols, colnames(adapted)), collapse = ","),
         paste(setdiff(colnames(adapted), expected_cols), collapse = ","))
  }
  leaked <- grep("latent|raw_cont|prepay_time|linear_predictor|^lp_|weibull|prepayment_rate|interaction_",
                 colnames(adapted))
  if (length(leaked) > 0) {
    fail("%s: DGP-internal columns leaked into schema: %s", where,
         paste(colnames(adapted)[leaked], collapse = ","))
  }
  if (nrow(adapted) != params$n_loans_per_scenario) {
    fail("%s: expected %d rows, got %d", where, params$n_loans_per_scenario, nrow(adapted))
  }
  expected_followup <- pmax(
    0L,
    floor(calendar_end - adapted$origination_month - adapted$grace_days / 30)
  )
  if (!all(adapted$observation_end == calendar_end) ||
      !all(adapted$followup_months == expected_followup)) {
    fail("%s: observation_end/followup_months inconsistent with grace-adjusted calendar cap %d", where, calendar_end)
  }
  # The core leakage invariant, checkable on the masked output alone.
  if (any(adapted$event_time > adapted$followup_months)) {
    fail("%s: event_time beyond follow-up (post-%d information leaked)", where, calendar_end)
  }
  if (any(adapted$event_time < 0 | adapted$event_time > adapted$installments)) {
    fail("%s: event_time outside [0, installments]", where)
  }
  if (!all(adapted$event_status %in% c("default", "prepaid", "matured", "censored"))) {
    fail("%s: unexpected event_status values", where)
  }
  if (!all(adapted$event_indicator == as.integer(adapted$event_status == "default"))) {
    fail("%s: event_indicator != (event_status == 'default')", where)
  }
  censored <- adapted$event_status == "censored"
  if (!all(adapted$event_time[censored] == adapted$followup_months[censored])) {
    fail("%s: censored rows must sit exactly at the follow-up cap", where)
  }
  if (!all(adapted$event_time[adapted$event_status == "matured"] ==
           adapted$installments[adapted$event_status == "matured"])) {
    fail("%s: matured rows must have event_time == installments", where)
  }
  oracle_cols <- paste0("oracle_S_", params$horizons)
  oracle_mat <- as.matrix(adapted[, oracle_cols, drop = FALSE])
  if (any(oracle_mat < 0 | oracle_mat > 1) || any(diff(t(oracle_mat)) > 1e-12)) {
    fail("%s: oracle survival outside [0,1] or not non-increasing in h", where)
  }
  invisible(adapted)
}

combine_adapted_views <- function(branch_list, scenario_grid, params,
                                  view = c("training", "evaluation")) {
  view <- match.arg(view)
  if (length(branch_list) != nrow(scenario_grid)) {
    stop("expected ", nrow(scenario_grid), " scenario branches, got ",
         length(branch_list), call. = FALSE)
  }
  ids <- vapply(branch_list, function(x) x$scenario_id[1], character(1))
  if (!setequal(ids, scenario_grid$scenario_id)) {
    stop("branch scenario_ids do not match scenario_grid", call. = FALSE)
  }
  branch_list <- branch_list[match(scenario_grid$scenario_id, ids)]
  for (branch in branch_list) validate_adapted(branch, params, view)
  combined <- do.call(rbind, branch_list)
  rownames(combined) <- NULL
  combined
}

# Plan parameters: every constant from PLAN.md in one place.
#
# Functions here are pure (no I/O, no globals read from the calling
# environment) so targets can hash them reliably. The two-date calendar
# design is the invariant to protect:
#   train_cutoff (48) < obs_end_date (84)
# and the last test vintage must still have max-horizon follow-up by
# obs_end_date (84 - 48 = 36 >= max(horizons)).

get_plan_params <- function() {
  list(
    # Calendar / observation design (PLAN.md: "Calendar/observation design")
    origination_months = 1:48,
    train_months = 1:36,
    test_months = 37:48,
    train_cutoff = 48L,
    obs_end_date = 84L,

    # Evaluation horizons (months)
    horizons = c(6L, 12L, 24L, 36L),

    # Loan contract options
    installments_options = c(12L, 24L, 36L, 48L),
    grace_days_options = c(15L, 30L, 45L, 60L),

    # Simulation scale and scenario grid (PLAN.md: "Scale & grid")
    n_loans_per_scenario = 20000L,
    censoring_rates = c(0.10, 0.30, 0.60),
    nonlinearity_levels = c("none", "moderate", "strong"),

    # Common seed; per-scenario seeds are derived deterministically in
    # make_scenario_grid() so branches are reproducible and independent.
    base_seed = 20261208L
  )
}

validate_plan_params <- function(params) {
  fail <- function(fmt, ...) {
    stop(sprintf(fmt, ...), call. = FALSE)
  }

  # The two dates must stay strictly separated, or Months 49-84 outcomes
  # would leak into training.
  if (!(params$train_cutoff < params$obs_end_date)) {
    fail(
      "train_cutoff (%s) must be < obs_end_date (%s)",
      params$train_cutoff, params$obs_end_date
    )
  }

  # Train/test must partition the origination span exactly.
  split_months <- c(params$train_months, params$test_months)
  if (anyDuplicated(split_months) || !setequal(split_months, params$origination_months)) {
    fail("train_months and test_months must partition origination_months without overlap")
  }

  # Every graded horizon must be observable for the last test vintage in
  # the evaluation view -- otherwise metrics are graded against censored
  # labels (the problem obs_end_date = 84 was introduced to solve).
  grading_followup <- params$obs_end_date - max(params$test_months)
  if (max(params$horizons) > grading_followup) {
    fail(
      "max horizon (%s) exceeds grading follow-up for last test vintage (%s months)",
      max(params$horizons), grading_followup
    )
  }

  if (any(params$horizons <= 0) || is.unsorted(params$horizons)) {
    fail("horizons must be positive and strictly increasing")
  }

  if (length(params$censoring_rates) == 0 || length(params$nonlinearity_levels) == 0) {
    fail("scenario grid axes (censoring_rates, nonlinearity_levels) must be non-empty")
  }

  invisible(params)
}

make_scenario_grid <- function(params) {
  grid <- expand.grid(
    censoring_rate = params$censoring_rates,
    nonlinearity_level = params$nonlinearity_levels,
    stringsAsFactors = FALSE
  )
  grid <- grid[
    order(
      grid$censoring_rate,
      match(grid$nonlinearity_level, params$nonlinearity_levels)
    ),
    ,
    drop = FALSE
  ]
  rownames(grid) <- NULL

  data.frame(
    scenario_id = sprintf(
      "c%02d_%s",
      round(grid$censoring_rate * 100),
      grid$nonlinearity_level
    ),
    censoring_rate = grid$censoring_rate,
    nonlinearity_level = grid$nonlinearity_level,
    seed = params$base_seed + seq_len(nrow(grid)) - 1L,
    stringsAsFactors = FALSE
  )
}

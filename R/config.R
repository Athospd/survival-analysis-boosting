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
    # Issue #6: Monte Carlo replication -- n_replicates independent
    # seeds per censoring x nonlinearity cell (90 scenario-replicates
    # of 10,000 loans; was 9 scenarios x 20,000 with one seed per cell).
    n_loans_per_scenario = 10000L,
    n_replicates = 10L,
    censoring_rates = c(0.10, 0.30, 0.60),
    nonlinearity_levels = c("none", "moderate", "strong"),

    # Common seed; per-scenario seeds are derived deterministically in
    # make_scenario_grid() so branches are reproducible and independent.
    base_seed = 20261208L,

    # Simulation DGP constants (Phase A Step 2, R/simulate.R)
    origination_start = "2020-01-01",
    weibull_shape = 1.15,
    weibull_scale = 84,
    # Log-hazard boost for the interaction flags (utilization > 0.9 &
    # grace_days >= 45) OR (bureau_score < 620 & utilization > 0.75) OR
    # (0.4 <= utilization <= 0.7 & bureau_score < 680 & grace >= 45;
    # the reordering mid-risk channel, issue #3), by nonlinearity
    # level (strengthened from 0/0.6/1.2)
    interaction_coefs = c(none = 0, moderate = 0.8, strong = 1.6),
    # Linear-predictor coefficients on observed features (so CoxPH is
    # correctly specified when nonlinearity = "none"). bureau_score is
    # per 100 points centred at 680; log_card_spend per SD unit (see
    # R/simulate.R for exact scaling).
    eta_coefs = list(
      utilization = 1.4,
      log_amount_limit = -0.30,
      installments = 0.015,
      grace_days = 0.012,
      bureau_score = -0.25,
      int_rate = 0.025,
      log_card_spend = 0.15
    ),
    # New-feature DGP constants (all driven by latent risk z + noise)
    bureau_mean = 700,
    bureau_z_coef = -45,
    bureau_noise_sd = 35,
    int_rate_intercept = 11,
    int_rate_z_coef = 3.2,
    int_rate_noise_sd = 1.5,
    card_spend_log_mean = 6.2,
    card_spend_z_coef = 0.4,
    card_spend_noise_sd = 0.5,
    # Vintage drift (issue #3): log-hazard term in centred, scaled
    # origination month -- later vintages are riskier at equal
    # covariates. Not a model feature (exogenous cohort effect).
    vintage_drift_coef = 0.3,
    # Covariate-dependent prepayment (issue #3): per-loan log-hazard
    # multiplier exp(0.045*(int_rate-12) - 0.6*(utilization-0.5)
    # + 0.0025*(bureau_score-680)); base rate calibrated per scenario
    # so the marginal prepaid share still hits the target rate.
    prepay_coefs = list(int_rate = 0.045, utilization = -0.6, bureau_score = 0.0025),
    amount_limit_log_mean = 9.5,
    amount_limit_log_sd = 0.65,
    amount_limit_noise_sd = 0.55,
    amount_limit_z_coef = -0.35,
    utilization_intercept = 0.1,
    utilization_z_slope = 1.1,
    utilization_beta_kappa = 5,
    # Categorical skews: sampling weights at z = 0, and per-option
    # log-weight slopes in latent risk z (higher z = longer term/grace)
    installments_weights = c(0.25, 0.30, 0.25, 0.20),
    installments_z_slopes = c(-0.55, -0.15, 0.25, 0.65),
    grace_weights = c(0.30, 0.30, 0.25, 0.15),
    grace_z_slopes = c(-0.65, -0.20, 0.30, 0.70)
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

  if (!isTRUE(params$weibull_shape > 0) || !isTRUE(params$weibull_scale > 0)) {
    fail("weibull_shape and weibull_scale must be positive")
  }
  if (!setequal(names(params$interaction_coefs), params$nonlinearity_levels)) {
    fail("interaction_coefs must be named by nonlinearity_levels")
  }
  if (!setequal(
    names(params$eta_coefs),
    c("utilization", "log_amount_limit", "installments", "grace_days",
      "bureau_score", "int_rate", "log_card_spend")
  )) {
    fail("eta_coefs must name utilization, log_amount_limit, installments, ",
         "grace_days, bureau_score, int_rate, log_card_spend")
  }
  if (!isTRUE(params$bureau_noise_sd > 0) ||
      !isTRUE(params$int_rate_noise_sd > 0) ||
      !isTRUE(params$card_spend_noise_sd > 0)) {
    fail("bureau/int_rate/card_spend noise SDs must be positive")
  }
  if (!setequal(names(params$prepay_coefs),
                c("int_rate", "utilization", "bureau_score"))) {
    fail("prepay_coefs must name int_rate, utilization, bureau_score")
  }
  if (length(params$installments_weights) != length(params$installments_options) ||
      length(params$installments_z_slopes) != length(params$installments_options) ||
      length(params$grace_weights) != length(params$grace_days_options) ||
      length(params$grace_z_slopes) != length(params$grace_days_options)) {
    fail("installment/grace weights and slopes must align with their options")
  }

  invisible(params)
}

make_scenario_grid <- function(params) {
  n_replicates <- params$n_replicates
  if (is.null(n_replicates) || length(n_replicates) != 1L ||
      !is.finite(n_replicates) || n_replicates < 1L) {
    stop("n_replicates must be a single positive integer", call. = FALSE)
  }
  grid <- expand.grid(
    censoring_rate = params$censoring_rates,
    nonlinearity_level = params$nonlinearity_levels,
    replicate_id = seq_len(n_replicates),
    stringsAsFactors = FALSE
  )
  grid <- grid[
    order(
      grid$censoring_rate,
      match(grid$nonlinearity_level, params$nonlinearity_levels),
      grid$replicate_id
    ),
    ,
    drop = FALSE
  ]
  rownames(grid) <- NULL

  data.frame(
    scenario_id = sprintf(
      "c%02d_%s_r%02d",
      round(grid$censoring_rate * 100),
      grid$nonlinearity_level,
      grid$replicate_id
    ),
    censoring_rate = grid$censoring_rate,
    nonlinearity_level = grid$nonlinearity_level,
    replicate_id = grid$replicate_id,
    seed = params$base_seed + seq_len(nrow(grid)) - 1L,
    stringsAsFactors = FALSE
  )
}

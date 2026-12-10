# Phase A Step 2: simulation generator.
#
# Per loan: latent risk z drives the business parameters
# (amount_limit log-normal, utilization Beta, installments and
# grace_days skewed by z). Default time is Weibull with log-hazard
#   log h(t|x) = log h0(t) + lp_linear(x) + gamma_level * interaction(x)
# where lp_linear is linear in the OBSERVED features (so CoxPH is
# correctly specified when nonlinearity = "none") and interaction(x)
# is the business-grounded flag (utilization > 0.9 & grace_days >= 45)
# OR (bureau_score < 620 & utilization > 0.75).
# gamma_level comes from params$interaction_coefs (none/moderate/strong).
# Additional origination-time features generated from the same latent
# risk z (+ independent noise): bureau_score (FICO-like, higher =
# safer), int_rate (lender pricing, % p.a.), credit_card_spend
# (monthly card spending, log-normal). All three also enter lp_linear
# (bureau per 100pts centred 680; int_rate per point centred 12;
# log card spend per SD), keeping CoxPH correctly specified at
# nonlinearity = "none".
#
# Prepayment time is an independent exponential draw whose rate is
# calibrated per scenario so P(prepay before default/maturity) hits
# the scenario's target censoring_rate (root-solved on the drawn
# event times). The survival clock starts at first_due_date
# (origination + grace_days) -- times here are months since first due.
#
# Output retains LATENT, calendar-uncensored times (continuous and
# ceiling()-discretised event/prepay times, plus the latent outcome
# time/status before any Month-48/84 calendar censoring). Step 3's
# adapter derives the training view (capped at train_cutoff = 48)
# and the evaluation view (observed to obs_end_date = 84) from these,
# so no post-48 information can leak into training.
# Columns prefixed latent_ are DGP internals for oracle/EDA use;
# the adapter must not expose them as model features.

sample_by_latent <- function(options, base_weights, slopes, z) {
  scores <- sweep(exp(outer(z, slopes)), 2, base_weights, "*")
  probs <- scores / rowSums(scores)
  cumprobs <- t(apply(probs, 1, cumsum))
  u <- runif(length(z))
  idx <- 1L + rowSums(u > cumprobs[, -ncol(cumprobs), drop = FALSE])
  options[idx]
}

calibrate_prepayment_rate <- function(cap_times, target, mult = rep(1, length(cap_times))) {
  f <- function(rate) mean(1 - exp(-rate * mult * cap_times)) - target
  if (f(10) < 0) {
    stop(
      "prepayment target ", target, " unreachable: even rate 10/month gives ",
      "P(prepay first) = ", f(10) + target,
      call. = FALSE
    )
  }
  uniroot(f, interval = c(1e-8, 10), tol = 1e-10)$root
}

simulate_loans <- function(scenario, params) {
  set.seed(as.integer(scenario$seed))
  n <- params$n_loans_per_scenario
  scenario_id <- scenario$scenario_id
  gamma <- unname(params$interaction_coefs[[scenario$nonlinearity_level]])

  # --- Business parameters (all driven by latent risk z) -------------------
  z <- rnorm(n)
  log_amount_limit <- params$amount_limit_log_mean +
    params$amount_limit_z_coef * z + rnorm(n, sd = params$amount_limit_noise_sd)
  amount_limit <- exp(log_amount_limit)

  util_mean <- plogis(params$utilization_intercept + params$utilization_z_slope * z)
  kappa <- params$utilization_beta_kappa
  utilization_ratio <- rbeta(n, util_mean * kappa, (1 - util_mean) * kappa)
  utilization_ratio <- pmin(pmax(utilization_ratio, 1e-6), 1 - 1e-6)
  amount_lend <- amount_limit * utilization_ratio

  bureau_score <- round(pmin(850, pmax(
    320,
    params$bureau_mean + params$bureau_z_coef * z +
      rnorm(n, sd = params$bureau_noise_sd)
  )))
  int_rate <- pmin(32, pmax(
    4,
    params$int_rate_intercept + params$int_rate_z_coef * z +
      rnorm(n, sd = params$int_rate_noise_sd)
  ))
  log_card_spend <- params$card_spend_log_mean +
    params$card_spend_z_coef * z + rnorm(n, sd = params$card_spend_noise_sd)
  credit_card_spend <- exp(log_card_spend)

  installments <- sample_by_latent(
    params$installments_options,
    base_weights = params$installments_weights,
    slopes = params$installments_z_slopes,
    z = z
  )
  grace_days <- sample_by_latent(
    params$grace_days_options,
    base_weights = params$grace_weights,
    slopes = params$grace_z_slopes,
    z = z
  )

  origination_month <- sample(params$origination_months, n, replace = TRUE)
  month_dates <- seq(
    as.Date(params$origination_start),
    by = "1 month",
    length.out = max(params$origination_months)
  )
  origination_date <- month_dates[origination_month]
  first_due_date <- origination_date + grace_days

  # --- Hazard: Weibull baseline x exp(linear + interaction) -----------------
  coefs <- params$eta_coefs
  lp_linear <- coefs$utilization * (utilization_ratio - 0.5) +
    coefs$log_amount_limit *
      ((log_amount_limit - params$amount_limit_log_mean) / params$amount_limit_log_sd) +
    coefs$installments * (installments - 30) +
    coefs$grace_days * (grace_days - 30) +
    coefs$bureau_score * ((bureau_score - 680) / 100) +
    coefs$int_rate * (int_rate - 12) +
    coefs$log_card_spend *
      ((log_card_spend - params$card_spend_log_mean) /
         sqrt(params$card_spend_z_coef^2 + params$card_spend_noise_sd^2)) +
    # Vintage drift (issue #3): exogenous cohort effect, not a feature
    params$vintage_drift_coef * ((origination_month - 24.5) / 24)
  # Third flag (issue #3): mid-risk profile (mid utilization, subprime-
  # adjacent bureau, long grace) that a linear model ranks mid-pack --
  # the boost reorders risk instead of only amplifying the
  # already-top-ranked group.
  interaction_flag <- (utilization_ratio > 0.9 & grace_days >= 45) |
    (bureau_score < 620 & utilization_ratio > 0.75) |
    (utilization_ratio >= 0.4 & utilization_ratio <= 0.7 &
       bureau_score < 680 & grace_days >= 45)
  linear_predictor <- lp_linear + gamma * interaction_flag

  u <- pmin(pmax(runif(n), 1e-12), 1 - 1e-12)
  event_time_raw_cont <- params$weibull_scale *
    (-log(u) * exp(-linear_predictor))^(1 / params$weibull_shape)

  # --- Prepayment: covariate-dependent exponential (issue #3) -------------
  # Per-loan multiplier: higher-rate / low-utilization / high-bureau
  # borrowers prepay faster (refinance incentive + ability). Base rate
  # calibrated so the marginal prepaid share still hits the target.
  prepay_mult <- exp(
    params$prepay_coefs$int_rate * (int_rate - 12) +
      params$prepay_coefs$utilization * (utilization_ratio - 0.5) +
      params$prepay_coefs$bureau_score * (bureau_score - 680)
  )
  cap_times <- pmin(event_time_raw_cont, installments)
  base_prepay_rate <- calibrate_prepayment_rate(
    cap_times, scenario$censoring_rate, mult = prepay_mult
  )
  prepayment_rate <- base_prepay_rate * prepay_mult
  prepay_time_cont <- rexp(n, rate = prepayment_rate)

  # --- Latent outcome (before any calendar censoring) ----------------------
  is_default <- event_time_raw_cont <= installments &
    event_time_raw_cont <= prepay_time_cont
  is_prepaid <- !is_default &
    prepay_time_cont < installments & prepay_time_cont < event_time_raw_cont
  outcome_status_latent <- ifelse(
    is_default, "default",
    ifelse(is_prepaid, "prepaid", "matured")
  )
  outcome_time_cont <- ifelse(
    is_default, event_time_raw_cont,
    ifelse(is_prepaid, prepay_time_cont, installments)
  )

  simulated <- data.frame(
    scenario_id = scenario_id,
    censoring_rate = scenario$censoring_rate,
    nonlinearity_level = scenario$nonlinearity_level,
    loan_id = sprintf("%s_%06d", scenario_id, seq_len(n)),
    origination_month = origination_month,
    origination_date = origination_date,
    first_due_date = first_due_date,
    grace_days = grace_days,
    installments = installments,
    amount_limit = amount_limit,
    amount_lend = amount_lend,
    utilization_ratio = utilization_ratio,
    bureau_score = bureau_score,
    int_rate = int_rate,
    credit_card_spend = credit_card_spend,
    latent_risk = z,
    lp_linear = lp_linear,
    interaction_flag = interaction_flag,
    interaction_coef = gamma,
    linear_predictor = linear_predictor,
    weibull_shape = params$weibull_shape,
    weibull_scale = params$weibull_scale,
    prepayment_rate = prepayment_rate,
    event_time_raw_cont = event_time_raw_cont,
    prepay_time_cont = prepay_time_cont,
    event_time_raw = ceiling(event_time_raw_cont),
    prepay_time_raw = ceiling(prepay_time_cont),
    outcome_time_latent = pmin(ceiling(outcome_time_cont), installments),
    outcome_status_latent = outcome_status_latent,
    stringsAsFactors = FALSE
  )

  validate_simulated(simulated, scenario, params)
  simulated
}

validate_simulated <- function(simulated, scenario, params) {
  n <- params$n_loans_per_scenario
  fail <- function(fmt, ...) stop(sprintf(fmt, ...), call. = FALSE)

  if (nrow(simulated) != n) {
    fail("scenario %s: expected %d loans, got %d", scenario$scenario_id, n, nrow(simulated))
  }
  if (anyDuplicated(simulated$loan_id)) {
    fail("scenario %s: duplicated loan_id", scenario$scenario_id)
  }
  if (!all(simulated$utilization_ratio > 0 & simulated$utilization_ratio < 1)) {
    fail("scenario %s: utilization_ratio outside (0, 1)", scenario$scenario_id)
  }
  if (!all(simulated$bureau_score >= 320 & simulated$bureau_score <= 850) ||
      !all(simulated$int_rate >= 4 & simulated$int_rate <= 32) ||
      !all(simulated$credit_card_spend > 0)) {
    fail("scenario %s: bureau_score/int_rate/credit_card_spend out of range",
         scenario$scenario_id)
  }
  if (!isTRUE(all.equal(
    simulated$amount_lend,
    simulated$amount_limit * simulated$utilization_ratio,
    tolerance = 1e-8
  ))) {
    fail("scenario %s: amount_lend != amount_limit * utilization_ratio", scenario$scenario_id)
  }
  if (!all(simulated$first_due_date == simulated$origination_date + simulated$grace_days)) {
    fail("scenario %s: first_due_date != origination_date + grace_days", scenario$scenario_id)
  }
  if (!all(simulated$origination_month %in% params$origination_months)) {
    fail("scenario %s: origination_month outside origination_months", scenario$scenario_id)
  }
  if (!all(simulated$installments %in% params$installments_options) ||
      !all(simulated$grace_days %in% params$grace_days_options)) {
    fail("scenario %s: installments/grace_days outside allowed options", scenario$scenario_id)
  }
  if (!all(simulated$outcome_time_latent >= 1 &
           simulated$outcome_time_latent <= simulated$installments)) {
    fail("scenario %s: outcome_time_latent outside [1, installments]", scenario$scenario_id)
  }
  # The calibrated prepayment rate must reproduce the target prepaid share
  # (within sampling error) as the latent status.
  prepaid_share <- mean(simulated$outcome_status_latent == "prepaid")
  if (abs(prepaid_share - scenario$censoring_rate) > 0.03) {
    fail(
      "scenario %s: latent prepaid share %.3f vs target %.2f (tol 0.03)",
      scenario$scenario_id, prepaid_share, scenario$censoring_rate
    )
  }
  invisible(simulated)
}

combine_simulated <- function(branch_list, scenario_grid, params) {
  if (length(branch_list) != nrow(scenario_grid)) {
    stop(
      "expected ", nrow(scenario_grid), " scenario branches, got ",
      length(branch_list),
      call. = FALSE
    )
  }
  ids <- vapply(branch_list, function(x) x$scenario_id[1], character(1))
  if (!setequal(ids, scenario_grid$scenario_id)) {
    stop("branch scenario_ids do not match scenario_grid", call. = FALSE)
  }
  branch_list <- branch_list[match(scenario_grid$scenario_id, ids)]

  combined <- do.call(rbind, branch_list)
  combined <- lapply(scenario_grid$scenario_id, function(id) {
    validate_simulated(
      combined[combined$scenario_id == id, ],
      scenario_grid[scenario_grid$scenario_id == id, ],
      params
    )
    combined[combined$scenario_id == id, ]
  })
  combined <- do.call(rbind, combined)
  rownames(combined) <- NULL
  combined
}

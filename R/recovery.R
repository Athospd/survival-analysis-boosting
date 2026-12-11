# Phase A Step 9b (issue #7): parameter-recovery and mechanism
# diagnostics. Sanity checks on the simulation study, not models:
# diagnostic refits use DGP-scaled covariates (fit_recovery_cox) on
# the training split only, to verify the pipeline recovers the
# planted parameters; compute_flag_mechanism_table shows whether the fitted
# models reprice the planted interaction group on the test split.

# DGP interaction flag (mirrors R/simulate.R; duplicated here so
# diagnostic/benchmark code does not touch the simulation function
# and force a simulated_all rebuild cascade).
dgp_interaction_flag <- function(utilization_ratio, bureau_score, grace_days) {
  (utilization_ratio > 0.9 & grace_days >= 45) |
    (bureau_score < 620 & utilization_ratio > 0.75) |
    (utilization_ratio >= 0.4 & utilization_ratio <= 0.7 &
       bureau_score < 680 & grace_days >= 45)
}

# Covariates on exactly the DGP's scaled/centred scales (R/simulate.R
# lp_linear), plus the drift term and interaction flag, which are
# deliberately not model features. On these scales the true
# coefficients are params$eta_coefs, params$vintage_drift_coef and
# params$interaction_coefs[[level]].
scaled_dgp_features <- function(data, params) {
  feats <- make_features(data)
  data.frame(
    utilization_c = data$utilization_ratio - 0.5,
    log_amount_limit_s = (feats$log_amount_limit -
      params$amount_limit_log_mean) / params$amount_limit_log_sd,
    installments_c = data$installments - 30,
    grace_days_c = data$grace_days - 30,
    bureau_score_s = (data$bureau_score - 680) / 100,
    int_rate_c = data$int_rate - 12,
    log_card_spend_s = (feats$log_credit_card_spend -
      params$card_spend_log_mean) /
      sqrt(params$card_spend_z_coef^2 + params$card_spend_noise_sd^2),
    drift_s = (data$origination_month - 24.5) / 24,
    interaction_flag = as.numeric(dgp_interaction_flag(
      data$utilization_ratio, data$bureau_score, data$grace_days)),
    stringsAsFactors = FALSE
  )
}

recovery_true_values <- function(params, nonlinearity_level) {
  e <- params$eta_coefs
  c(
    utilization_c = e$utilization,
    log_amount_limit_s = e$log_amount_limit,
    installments_c = e$installments,
    grace_days_c = e$grace_days,
    bureau_score_s = e$bureau_score,
    int_rate_c = e$int_rate,
    log_card_spend_s = e$log_card_spend,
    drift_s = params$vintage_drift_coef,
    interaction_flag = unname(params$interaction_coefs[[nonlinearity_level]])
  )
}

fit_recovery_cox <- function(train_data, params) {
  df <- scaled_dgp_features(train_data, params)
  df$event_time <- train_data$event_time
  df$event_indicator <- train_data$event_indicator
  fit <- survival::coxph(
    survival::Surv(event_time, event_indicator) ~ ., data = df
  )
  beta <- stats::coef(fit)
  se <- sqrt(diag(stats::vcov(fit)))
  # Baseline cumulative hazard at the DGP-scaled zero profile (all
  # scaled covariates 0, flag 0, drift 0) via the pipeline's own
  # Breslow estimator with the fitted model's eta in the risk-set
  # denominators (eta = 0 would ignore risk heterogeneity and
  # overstate H0 by the mean-exp(eta) factor).
  eta_train <- as.numeric(stats::predict(fit, type = "lp"))
  h0 <- breslow_cumhaz(
    train_data$event_time, train_data$event_indicator,
    eta = eta_train, horizons = params$horizons
  )
  list(
    scenario_id = train_data$scenario_id[1],
    censoring_rate = train_data$censoring_rate[1],
    nonlinearity_level = train_data$nonlinearity_level[1],
    term = names(beta), estimate = unname(beta), se = unname(se[names(beta)]),
    horizons = params$horizons, H0 = h0
  )
}

combine_recovery <- function(fits, params) {
  do.call(rbind, lapply(fits, function(f) {
    true <- recovery_true_values(params, f$nonlinearity_level)[f$term]
    data.frame(
      scenario_id = f$scenario_id,
      censoring_rate = f$censoring_rate,
      nonlinearity_level = f$nonlinearity_level,
      term = f$term,
      estimate = f$estimate,
      se = f$se,
      ci_lo = f$estimate - 1.96 * f$se,
      ci_hi = f$estimate + 1.96 * f$se,
      true_value = unname(true),
      covers = unname(true) >= f$estimate - 1.96 * f$se &
        unname(true) <= f$estimate + 1.96 * f$se,
      stringsAsFactors = FALSE
    )
  }))
}

combine_baseline_recovery <- function(fits, params) {
  do.call(rbind, lapply(fits, function(f) {
    h0_true <- (f$horizons / params$weibull_scale)^params$weibull_shape
    data.frame(
      scenario_id = f$scenario_id,
      nonlinearity_level = f$nonlinearity_level,
      horizon = f$horizons,
      H0_est = f$H0,
      H0_true = h0_true,
      ratio = f$H0 / h0_true,
      stringsAsFactors = FALSE
    )
  }))
}

# Covariate-dependent prepayment recovery: cause-specific Cox for
# the prepayment hazard on the training-view train split (prepaid =
# event, default/matured/calendar-censored = censored), covariates
# on the DGP's raw centred scales. True values: params$prepay_coefs.
fit_prepay_recovery <- function(training_train, params) {
  branches <- if (is.data.frame(training_train)) list(training_train) else training_train
  do.call(rbind, lapply(branches, function(train_data) {
    df <- data.frame(
      int_rate = train_data$int_rate - 12,
      utilization = train_data$utilization_ratio - 0.5,
      bureau_score = train_data$bureau_score - 680,
      event_time = train_data$event_time,
      event = as.integer(train_data$event_status == "prepaid"),
      stringsAsFactors = FALSE
    )
    fit <- survival::coxph(survival::Surv(event_time, event) ~ ., data = df)
    beta <- stats::coef(fit)
    se <- sqrt(diag(stats::vcov(fit)))
    # prepay_coefs is a list in plan_params; coerce to numeric vector
    # (a list passed to data.frame() would splice into columns).
    true_value <- as.numeric(params$prepay_coefs[names(beta)])
    data.frame(
      scenario_id = train_data$scenario_id[1],
      nonlinearity_level = train_data$nonlinearity_level[1],
      term = names(beta),
      estimate = unname(beta),
      se = unname(se[names(beta)]),
      ci_lo = unname(beta - 1.96 * se[names(beta)]),
      ci_hi = unname(beta + 1.96 * se[names(beta)]),
      true_value = true_value,
      covers = true_value >= unname(beta - 1.96 * se[names(beta)]) &
        true_value <= unname(beta + 1.96 * se[names(beta)]),
      stringsAsFactors = FALSE
    )
  }))
}

# Breslow-vs-Efron tie sensitivity at one scenario (#7.3): monthly
# ceiling() times give heavy ties. The pipeline fits CoxPH with
# survival's default Efron ties for beta and its own grouped-data
# (cloglog) baseline estimator given eta (R/breslow.R). Compare both
# tie treatments for beta, and the resulting baselines.
ties_diagnostic_tables <- function(training_train, params,
                                   scenario_id = "c30_none_r01") {
  branches <- if (is.data.frame(training_train)) list(training_train) else training_train
  train_data <- NULL
  for (br in branches) {
    if (identical(br$scenario_id[1], scenario_id)) train_data <- br
  }
  if (is.null(train_data)) {
    stop("ties diagnostic scenario not found: ", scenario_id, call. = FALSE)
  }
  df <- cbind(
    make_features(train_data)[, MODEL_FEATURES, drop = FALSE],
    event_time = train_data$event_time,
    event_indicator = train_data$event_indicator
  )
  fit_efron <- survival::coxph(
    survival::Surv(event_time, event_indicator) ~ .,
    data = df, ties = "efron"
  )
  fit_breslow <- survival::coxph(
    survival::Surv(event_time, event_indicator) ~ .,
    data = df, ties = "breslow"
  )
  eta_e <- as.numeric(stats::predict(fit_efron, type = "lp"))
  eta_b <- as.numeric(stats::predict(fit_breslow, type = "lp"))
  h0_e <- breslow_cumhaz(df$event_time, df$event_indicator, eta_e, params$horizons)
  h0_b <- breslow_cumhaz(df$event_time, df$event_indicator, eta_b, params$horizons)
  list(
    coef = data.frame(
      term = names(stats::coef(fit_efron)),
      beta_efron = unname(stats::coef(fit_efron)),
      beta_breslow = unname(stats::coef(fit_breslow)),
      diff = unname(stats::coef(fit_efron) - stats::coef(fit_breslow)),
      stringsAsFactors = FALSE
    ),
    baseline = data.frame(
      scenario_id = scenario_id,
      horizon = params$horizons,
      H0_efron_beta = h0_e,
      H0_breslow_beta = h0_b,
      ratio = h0_b / h0_e,
      stringsAsFactors = FALSE
    )
  )
}

# Mechanism check (#7.2): mean predicted probability vs observed
# crude prevalence by planted-flag group on the test split, for the
# two binary code0 models. If XGBoost reprices the flagged
# (interaction) group relative to LR -- beyond what their shared
# linear terms imply -- the table shows it directly.
compute_flag_mechanism_table <- function(predictions, evaluation_test, params) {
  truth <- make_eval_truth(evaluation_test, params$horizons)
  ev <- evaluation_test
  ev$flag <- dgp_interaction_flag(
    ev$utilization_ratio, ev$bureau_score, ev$grace_days
  )
  preds <- predictions[
    predictions$model %in% c("logistic_regression", "xgboost_binary") &
      predictions$variant == "code0", ]
  merged <- merge(
    preds, truth, by = c("scenario_id", "loan_id", "horizon"), sort = FALSE
  )
  merged <- merge(
    merged,
    ev[, c("scenario_id", "loan_id", "nonlinearity_level", "flag")],
    by = c("scenario_id", "loan_id"), sort = FALSE
  )
  if (nrow(merged) != nrow(preds)) {
    stop("flag mechanism merge mismatch", call. = FALSE)
  }
  agg <- aggregate(
    cbind(prob, y) ~ scenario_id + nonlinearity_level + model + horizon + flag,
    data = merged, mean
  )
  n_tbl <- aggregate(
    loan_id ~ scenario_id + nonlinearity_level + model + horizon + flag,
    data = merged, length
  )
  out <- merge(agg, n_tbl, by = c(
    "scenario_id", "nonlinearity_level", "model", "horizon", "flag"
  ))
  names(out)[names(out) == "prob"] <- "mean_pred"
  names(out)[names(out) == "y"] <- "prevalence"
  names(out)[names(out) == "loan_id"] <- "n"
  out[order(out$scenario_id, out$model, out$horizon, out$flag), ]
}

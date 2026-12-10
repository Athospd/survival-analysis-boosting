# Competing-risks (crude CIF) survival variants.
#
# Net-risk models (Phase A Step 7-8) treat early payoff as censoring
# and estimate P(default by h) with prepayment removed. These variants
# instead estimate the CRUDE cumulative incidence
#   CIF_default(h|x) = P(default by h, before prepay/maturity | x)
# from two cause-specific hazard models (default cause; prepay cause)
# combined by Aalen-Johansen:
#   CIF_d(h) = sum_{t_j <= h} S(t_j- | x) * dH0_d(t_j) * exp(eta_d(x))
#   S(t_j- | x) = exp(-H0_d(t_j-) exp(eta_d(x)) - H0_p(t_j-) exp(eta_p(x)))
# Matured-at-term and calendar-censored loans are censored for both
# causes. This targets the same crude estimand as the binary ground
# truth (prepaid-before-h coded 0), so Brier scores are comparable
# across framings; unlike net risk it needs no independence assumption
# between the default and prepayment processes.

cif_from_causes <- function(inc_default, inc_prepay, eta_d, eta_p,
                            loan_id, horizons, model_label,
                            installments = NULL) {
  grid_times <- sort(unique(c(inc_default$time, inc_prepay$time)))
  grid_times <- grid_times[grid_times <= max(horizons)]
  d_at <- inc_default$dH0[match(grid_times, inc_default$time)]
  p_at <- inc_prepay$dH0[match(grid_times, inc_prepay$time)]
  d_at[is.na(d_at)] <- 0
  p_at[is.na(p_at)] <- 0

  r_d <- exp(eta_d); r_p <- exp(eta_p)
  cif <- numeric(length(loan_id))
  cum_d <- 0; cum_p <- 0
  out <- list()
  for (j in seq_along(grid_times)) {
    t <- grid_times[j]
    surv_before <- exp(-cum_d * r_d - cum_p * r_p)
    if (d_at[j] > 0 || p_at[j] > 0) {
      # Exact discrete-time increment: total hazard mass at t split by
      # cause share. (The plug-in S * dH0_d * r_d can exceed 1 for
      # extreme risk scores when dH0_d * r_d > 1.) Loans are only at
      # risk until their own contract maturity.
      active <- if (is.null(installments)) TRUE else (t <= installments)
      haz_d <- d_at[j] * r_d * active
      haz_total <- haz_d + p_at[j] * r_p * active
      prob_event <- 1 - exp(-haz_total)
      default_share <- ifelse(haz_total > 0, haz_d / haz_total, 0)
      cif <- cif + surv_before * prob_event * default_share
    }
    cum_d <- cum_d + d_at[j]
    cum_p <- cum_p + p_at[j]
    if (t %in% horizons) {
      out[[as.character(t)]] <- data.frame(
        model = model_label, loan_id = loan_id, horizon = t, prob = cif,
        stringsAsFactors = FALSE
      )
    }
  }
  # Monthly grid: every horizon is an event-time grid point (both causes
  # have events in essentially every month at these sample sizes).
  for (h in horizons) {
    if (is.null(out[[as.character(h)]])) {
      stop("internal: horizon ", h, " not on event-time grid", call. = FALSE)
    }
  }
  do.call(rbind, out[as.character(horizons)])
}

# --- Real-data cause-specific fits -------------------------------------------

cause_event_indicator <- function(data, cause = c("default", "prepaid")) {
  cause <- match.arg(cause)
  as.integer(data$event_status == cause)
}

fit_real_coxph_crude <- function(sampled_train, test_data, real_params) {
  feats <- real_feature_matrices(sampled_train, test_data)
  fit_cause <- function(cause) {
    df <- data.frame(
      feats$train,
      event_time = sampled_train$event_time,
      event_indicator = cause_event_indicator(sampled_train, cause)
    )
    survival::coxph(survival::Surv(event_time, event_indicator) ~ ., data = df)
  }
  list(
    model = "coxph_crude",
    fit_default = fit_cause("default"),
    fit_prepay = fit_cause("prepaid"),
    feature_cols = feats$feature_cols,
    purpose_levels = feats$purpose_levels,
    medians = feats$medians
  )
}

fit_real_xgboost_survival_crude <- function(sampled_train, test_data, real_params) {
  feats <- real_feature_matrices(sampled_train, test_data)
  folds <- make_group_folds(sampled_train$origination_month, 3L)
  fit_cause <- function(cause) {
    ind <- cause_event_indicator(sampled_train, cause)
    y_surv <- ifelse(ind == 1L, sampled_train$event_time, -sampled_train$event_time)
    tune_xgb_generic(
      feats$train, y_surv, folds,
      objective = "survival:cox", eval_metric = "cox-nloglik", maximize = FALSE
    )
  }
  tuned_d <- fit_cause("default")
  tuned_p <- fit_cause("prepaid")
  list(
    model = "xgboost_survival_crude",
    fit_default = tuned_d$fit,
    fit_prepay = tuned_p$fit,
    tuning_default = tuned_d$tuning,
    tuning_prepay = tuned_p$tuning,
    feature_cols = feats$feature_cols,
    purpose_levels = feats$purpose_levels,
    medians = feats$medians
  )
}

real_cause_eta <- function(fit_crude, cause, sampled_train, data) {
  suffix <- if (cause == "prepaid") "fit_prepay" else "fit_default"
  if (grepl("coxph", fit_crude$model)) {
    pseudo <- list(model = "coxph", fit = fit_crude[[suffix]])
  } else {
    pseudo <- list(model = "xgboost_survival", fit = fit_crude[[suffix]])
  }
  real_survival_eta(pseudo, sampled_train, data)
}

predict_real_crude <- function(fit_crude, sampled_train, test_data,
                               real_params, plan_params) {
  eta_d_train <- real_cause_eta(fit_crude, "default", sampled_train, sampled_train)
  eta_p_train <- real_cause_eta(fit_crude, "prepaid", sampled_train, sampled_train)
  eta_d_test <- real_cause_eta(fit_crude, "default", sampled_train, test_data)
  eta_p_test <- real_cause_eta(fit_crude, "prepaid", sampled_train, test_data)

  inc_d <- breslow_increments(
    sampled_train$event_time,
    cause_event_indicator(sampled_train, "default"), eta_d_train
  )
  inc_p <- breslow_increments(
    sampled_train$event_time,
    cause_event_indicator(sampled_train, "prepaid"), eta_p_train
  )
  out <- cif_from_causes(inc_d, inc_p, eta_d_test, eta_p_test,
                         test_data$loan_id, plan_params$horizons, fit_crude$model,
                         installments = test_data$installments)
  if (any(!is.finite(out$prob)) || any(out$prob < 0 | out$prob > 1)) {
    stop("crude CIF probabilities outside [0, 1] for model ", fit_crude$model,
         call. = FALSE)
  }
  out
}

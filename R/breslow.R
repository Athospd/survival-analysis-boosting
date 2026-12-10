# Phase A Step 8: baseline-hazard conversion of survival fits to
# probabilities. (Functions keep their historical "breslow" names;
# the estimator changed under issue #7.3 -- see below.)
#
# For each survival model (CoxPH, XGBoost survival:cox) and scenario:
#   1. risk scores eta on the training split (CoxPH linear predictor,
#      XGBoost cox margin = log hazard ratio),
#   2. baseline cumulative hazard H0(h) from the training split's
#      (event_time, event_indicator, eta), accumulated over event
#      times t <= h,
#   3. P(default by h | x) = 1 - exp(-H0(h) * exp(eta_x))
#      for every test-split loan and horizon in params$horizons.
# The baseline is estimated on TRAINING-VIEW terms only (Month-48
# censoring); Months 49-84 information never enters, consistent with
# the two-date design. Centering is irrelevant: train and test etas
# come from the same predict function, and H0 absorbs any centering.
#
# Estimator (issue #7.3): event times are monthly-ceilinged, so the
# data are grouped/discrete with heavy ties. The classic Breslow
# increment dN(t) / sum_{i: time_i >= t} exp(eta_i) is biased DOWN
# for grouped data (it ignores that failures within a month are
# selected on exp(eta)); measured on the #7 recovery diagnostic it
# understates the true Weibull baseline by ~13% in the training
# view. We therefore use the exact grouped proportional-hazards
# (cloglog) increments: per event time t, dH0(t) solves
#   sum_{i: time_i >= t} (1 - exp(-dH0(t) * exp(eta_i))) = dN(t),
# the grouped-data likelihood equation for the baseline given eta.
# On the recovery diagnostic this moves the baseline ratio from
# ~0.87 to ~0.90 (residual gap is training-view calendar
# censoring/grouping, quantified in report_methodology). Efron vs
# Breslow tie handling for beta itself is immaterial (<= ~1% on
# baselines at c30_none; see ties_diagnostic_tables in R/recovery.R).
grouped_baseline_increments <- function(times, status, eta) {
  if (any(!is.finite(eta))) {
    stop("non-finite risk scores passed to baseline estimator", call. = FALSE)
  }
  risk <- exp(eta)
  event_times <- sort(unique(times[status == 1L]))
  if (length(event_times) == 0L) {
    stop("no events in training split; baseline undefined", call. = FALSE)
  }
  increments <- vapply(event_times, function(t) {
    idx <- times >= t
    d <- sum(status[times == t])
    if (d == 0L) return(0)
    r <- risk[idx]
    f <- function(dH) sum(1 - exp(-dH * r)) - d
    hi <- max(d / sum(r), 1e-12)
    while (f(hi) < 0 && hi < 1e6) hi <- hi * 2
    if (f(hi) < 0) {
      # Degenerate bin (essentially the whole risk set failed):
      # fall back to the Breslow increment rather than fail.
      return(d / sum(r))
    }
    uniroot(f, c(0, hi), tol = 1e-10)$root
  }, numeric(1))
  list(time = event_times, dH0 = increments)
}

breslow_cumhaz <- function(times, status, eta, horizons) {
  inc <- grouped_baseline_increments(times, status, eta)
  vapply(horizons, function(h) sum(inc$dH0[inc$time <= h]), numeric(1))
}

# Per-event-time baseline increments dH0(t) (competing-risks CIF).
breslow_increments <- function(times, status, eta) {
  inc <- grouped_baseline_increments(times, status, eta)
  data.frame(time = inc$time, dH0 = inc$dH0)
}

survival_eta <- function(fit_result, data) {
  features <- make_features(data)[, fit_result$feature_cols, drop = FALSE]
  if (fit_result$model == "coxph") {
    loadNamespace("survival")
    as.numeric(stats::predict(
      fit_result$fit, newdata = features, type = "lp"
    ))
  } else if (fit_result$model == "xgboost_survival") {
    # XGBoost's R predict for survival:cox returns HAZARD RATIOS
    # exp(margin), all positive (verified on 3.2.1.1: output_margin=TRUE
    # returns the identical values). The Breslow conversion needs the
    # margin (log hazard ratio), so log-transform; guard loudly in
    # case a future XGBoost version returns raw margins instead.
    pred <- as.numeric(predict(
      fit_result$fit,
      xgboost::xgb.DMatrix(as.matrix(features)),
      output_margin = TRUE
    ))
    if (any(!is.finite(pred)) || any(pred <= 0)) {
      stop("xgboost survival predictions expected positive hazard ratios; ",
           "got non-positive values (prediction behavior may have changed)",
           call. = FALSE)
    }
    log(pred)
  } else {
    stop("survival_eta() called for non-survival model: ", fit_result$model,
         call. = FALSE)
  }
}

predict_survival_probabilities <- function(fit_result, train_data, test_data, params) {
  scenario_id <- fit_result$scenario_id
  if (!identical(train_data$scenario_id[1], scenario_id) ||
      !identical(test_data$scenario_id[1], scenario_id)) {
    stop("survival prediction branch misalignment for scenario ", scenario_id,
         call. = FALSE)
  }

  eta_train <- survival_eta(fit_result, train_data)
  eta_test <- survival_eta(fit_result, test_data)
  cumhaz0 <- breslow_cumhaz(
    train_data$event_time, train_data$event_indicator, eta_train, params$horizons
  )
  if (any(diff(cumhaz0) < 0)) {
    stop("Breslow cumulative hazard decreased (scenario ", scenario_id, ")",
         call. = FALSE)
  }

  prob_mat <- 1 - exp(-outer(exp(eta_test), cumhaz0))
  out <- data.frame(
    scenario_id = scenario_id,
    model = fit_result$model,
    loan_id = rep(test_data$loan_id, times = length(params$horizons)),
    horizon = rep(params$horizons, each = nrow(test_data)),
    prob = as.numeric(prob_mat),
    stringsAsFactors = FALSE
  )
  if (any(!is.finite(out$prob)) || any(out$prob < 0 | out$prob > 1)) {
    stop("survival probabilities outside [0, 1] (scenario ", scenario_id, ")",
         call. = FALSE)
  }
  out
}

combine_survival_predictions <- function(coxph_branches, xgboost_branches, scenario_grid) {
  if (length(coxph_branches) != nrow(scenario_grid) ||
      length(xgboost_branches) != nrow(scenario_grid)) {
    stop("expected ", nrow(scenario_grid), " branches per survival model",
         call. = FALSE)
  }
  combined <- do.call(rbind, c(coxph_branches, xgboost_branches))
  ids <- vapply(
    c(coxph_branches, xgboost_branches),
    function(x) sprintf("%s|%s", x$scenario_id[1], x$model[1]),
    character(1)
  )
  expected_ids <- c(
    sprintf("%s|coxph", scenario_grid$scenario_id),
    sprintf("%s|xgboost_survival", scenario_grid$scenario_id)
  )
  if (!setequal(ids, expected_ids)) {
    stop("survival prediction branches do not match scenario x model grid",
         call. = FALSE)
  }
  rownames(combined) <- NULL
  combined
}

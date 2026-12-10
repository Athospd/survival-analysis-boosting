# Competing-risks (crude CIF) survival variants -- simulated branch.
# Port of the Phase B real-data implementation: cause-specific hazard
# models for default and prepay (matured/calendar-censored = censored
# for both), combined via Aalen-Johansen into the crude cumulative
# incidence of default before prepayment/maturity:
#   CIF_d(h) = sum_{t_j <= h} S(t_j- | x) * P(event at t_j is default)
# with S(t_j-) = exp(-H0_d(t_j-) r_d - H0_p(t_j-) r_p) and the discrete
# hazard split by cause share (bounded in [0,1] for extreme scores).
# In the simulation prepayment is independent by construction, so the
# net-risk estimand is valid too; CIF vs net is an estimand choice,
# scored here against the same crude ground truth as every other model.

cif_from_causes <- function(inc_default, inc_prepay, eta_d, eta_p,
                            loan_id, horizons, model_label, scenario_id,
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
      # Loans are only at risk until their own contract maturity.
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
        scenario_id = scenario_id, model = model_label,
        loan_id = loan_id, horizon = t, prob = cif,
        stringsAsFactors = FALSE
      )
    }
  }
  for (h in horizons) {
    if (is.null(out[[as.character(h)]])) {
      stop("internal: horizon ", h, " not on event-time grid", call. = FALSE)
    }
  }
  do.call(rbind, out[as.character(horizons)])
}

cause_event_indicator <- function(data, cause = c("default", "prepaid")) {
  cause <- match.arg(cause)
  as.integer(data$event_status == cause)
}

sim_cause_eta <- function(fit_obj, model_type, data, feature_cols) {
  features <- make_features(data)[, feature_cols, drop = FALSE]
  if (model_type == "coxph") {
    loadNamespace("survival")
    as.numeric(stats::predict(fit_obj, newdata = features, type = "lp"))
  } else {
    pred <- as.numeric(predict(
      fit_obj, xgboost::xgb.DMatrix(as.matrix(features)),
      output_margin = TRUE
    ))
    if (any(!is.finite(pred)) || any(pred <= 0)) {
      stop("xgboost survival predictions expected positive hazard ratios",
           call. = FALSE)
    }
    log(pred)
  }
}

fit_coxph_crude_scenario <- function(train_data, params) {
  features <- make_features(train_data)
  fit_cause <- function(cause) {
    df <- cbind(
      features,
      event_time = train_data$event_time,
      event_indicator = cause_event_indicator(train_data, cause)
    )
    survival::coxph(
      survival::Surv(event_time, event_indicator) ~ ., data = df,
      x = TRUE, y = TRUE
    )
  }
  list(
    model = "coxph_crude",
    scenario_id = train_data$scenario_id[1],
    fit_default = fit_cause("default"),
    fit_prepay = fit_cause("prepaid"),
    feature_cols = MODEL_FEATURES
  )
}

tune_sim_survival_cause <- function(X, y_surv, folds, max_nrounds = 400L) {
  grid <- xgb_tune_grid()
  n_folds <- max(folds)
  tuning <- do.call(rbind, lapply(seq_len(nrow(grid)), function(i) {
    cfg <- grid[i, ]
    fold_score <- numeric(n_folds); fold_best <- integer(n_folds)
    for (k in seq_len(n_folds)) {
      tr_idx <- folds != k; va_idx <- folds == k
      dtr <- xgboost::xgb.DMatrix(X[tr_idx, , drop = FALSE], label = y_surv[tr_idx])
      dva <- xgboost::xgb.DMatrix(X[va_idx, , drop = FALSE], label = y_surv[va_idx])
      fit <- xgboost::xgb.train(
        params = xgb_base_params("survival:cox", "cox-nloglik", cfg),
        data = dtr, nrounds = max_nrounds,
        evals = list(val = dva), early_stopping_rounds = 30L, verbose = 0
      )
      fold_best[k] <- xgb_best_iteration(fit, maximize = FALSE)
      log_df <- xgb_eval_log(fit)
      score_col <- grep("cox", colnames(log_df), value = TRUE)[1]
      fold_score[k] <- min(log_df[[score_col]])
    }
    data.frame(
      eta = cfg$eta, max_depth = cfg$max_depth, lambda = cfg$lambda,
      mean_cox_nloglik = mean(fold_score),
      median_best_iteration = median(fold_best)
    )
  }))
  best_row <- which.min(tuning$mean_cox_nloglik)
  final_rounds <- max(10L, round(tuning$median_best_iteration[best_row]))
  final_fit <- xgboost::xgb.train(
    params = xgb_base_params("survival:cox", "cox-nloglik", grid[best_row, ]),
    data = xgboost::xgb.DMatrix(X, label = y_surv),
    nrounds = final_rounds, verbose = 0
  )
  list(fit = final_fit, best_params = grid[best_row, ],
       final_rounds = final_rounds, tuning = tuning)
}

fit_xgboost_survival_crude_scenario <- function(train_data, params) {
  X <- as.matrix(make_features(train_data)[, MODEL_FEATURES])
  folds <- make_group_folds(train_data$origination_month, 3L)
  fit_cause <- function(cause) {
    ind <- cause_event_indicator(train_data, cause)
    y_surv <- ifelse(ind == 1L, train_data$event_time, -train_data$event_time)
    tune_sim_survival_cause(X, y_surv, folds)
  }
  tuned_d <- fit_cause("default")
  tuned_p <- fit_cause("prepaid")
  list(
    model = "xgboost_survival_crude",
    scenario_id = train_data$scenario_id[1],
    fit_default = tuned_d$fit,
    fit_prepay = tuned_p$fit,
    tuning_default = tuned_d$tuning,
    tuning_prepay = tuned_p$tuning,
    feature_cols = MODEL_FEATURES
  )
}

predict_sim_crude <- function(fit_crude, train_data, test_data, params) {
  model_type <- if (grepl("coxph", fit_crude$model)) "coxph" else "xgboost"
  eta_d_train <- sim_cause_eta(fit_crude$fit_default, model_type, train_data, fit_crude$feature_cols)
  eta_p_train <- sim_cause_eta(fit_crude$fit_prepay, model_type, train_data, fit_crude$feature_cols)
  eta_d_test <- sim_cause_eta(fit_crude$fit_default, model_type, test_data, fit_crude$feature_cols)
  eta_p_test <- sim_cause_eta(fit_crude$fit_prepay, model_type, test_data, fit_crude$feature_cols)

  inc_d <- breslow_increments(
    train_data$event_time,
    cause_event_indicator(train_data, "default"), eta_d_train
  )
  inc_p <- breslow_increments(
    train_data$event_time,
    cause_event_indicator(train_data, "prepaid"), eta_p_train
  )
  out <- cif_from_causes(inc_d, inc_p, eta_d_test, eta_p_test,
                         test_data$loan_id, params$horizons,
                         fit_crude$model, fit_crude$scenario_id,
                         installments = test_data$installments)
  if (any(!is.finite(out$prob)) || any(out$prob < 0 | out$prob > 1)) {
    stop("crude CIF probabilities outside [0, 1] for model ", fit_crude$model,
         call. = FALSE)
  }
  out
}

combine_crude_predictions <- function(coxph_branches, xgboost_branches, scenario_grid) {
  if (length(coxph_branches) != nrow(scenario_grid) ||
      length(xgboost_branches) != nrow(scenario_grid)) {
    stop("expected ", nrow(scenario_grid), " branches per crude model", call. = FALSE)
  }
  combined <- do.call(rbind, c(coxph_branches, xgboost_branches))
  ids <- vapply(
    c(coxph_branches, xgboost_branches),
    function(x) sprintf("%s|%s", x$scenario_id[1], x$model[1]),
    character(1)
  )
  expected_ids <- c(
    sprintf("%s|coxph_crude", scenario_grid$scenario_id),
    sprintf("%s|xgboost_survival_crude", scenario_grid$scenario_id)
  )
  if (!setequal(ids, expected_ids)) {
    stop("crude prediction branches do not match scenario x model grid", call. = FALSE)
  }
  rownames(combined) <- NULL
  combined
}

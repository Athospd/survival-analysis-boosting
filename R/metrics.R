# Phase A Step 9: metrics on the shared test population.
#
# Ground truth comes from the EVALUATION view (Month-84) test split:
#   y_h = 1 if an observed default occurred with event_time <= h,
#         0 otherwise (prepaid/matured/censored at or before h, or any
#         outcome after h).
# This is the single shared test population per horizon: NO loan is
# excluded (including loans the Exclude-variant binary models dropped
# from their TRAINING labels), so every model/variant is scored on
# identical (loan, horizon) rows. Prepaid-before-h loans enter as
# y = 0; IPCW-style handling is explicitly deferred (PLAN.md).
#
# Predictions assembled here:
#   logistic_regression / xgboost_binary -- from Step-7 fits (per
#     horizon x label-construction variant; variant kept in output)
#   coxph / xgboost_survival -- Step-8 Breslow probabilities
#     (variant "n/a": survival framing has no label construction)
#   oracle -- 1 - oracle_S_h from the evaluation view (Phase A only)

MODEL_ORDER <- c(
  "null", "flag_only",
  "logistic_regression", "xgboost_binary", "coxph", "coxph_crude",
  "xgboost_survival", "xgboost_survival_crude", "oracle_crude", "oracle"
)

# Applicable (model, variant) combos: binary models carry the label-
# construction variant; survival models and the oracle do not ("n/a").
# null / flag_only are issue-#7 benchmarks on the code0 labels:
# training-prevalence-only and training flag-group-rate predictions.
model_variant_combos <- function() {
  rbind(
    expand.grid(model = c("logistic_regression", "xgboost_binary"),
                variant = c("exclude", "code0"), stringsAsFactors = FALSE),
    data.frame(
      model = c("coxph", "coxph_crude", "xgboost_survival",
                "xgboost_survival_crude", "oracle_crude", "oracle"),
      variant = "n/a", stringsAsFactors = FALSE
    ),
    data.frame(
      model = c("null", "flag_only"),
      variant = "code0", stringsAsFactors = FALSE
    )
  )
}

# Benchmark predictions (issue #7.2): per scenario x horizon, from
# the training split's code0 binary labels only -- constant training
# prevalence ("null"), and the empirical default rate within the
# planted-flag groups ("flag_only"; the flag is a deterministic
# function of observed features, computed identically here and in
# R/recovery.R via dgp_interaction_flag()).
benchmark_predictions <- function(binary_datasets_all, evaluation_test, params) {
  code0 <- binary_datasets_all[binary_datasets_all$variant == "code0", ]
  do.call(rbind, lapply(params$horizons, function(h) {
    ch <- code0[code0$horizon == h, ]
    ch_flag <- dgp_interaction_flag(
      ch$utilization_ratio, ch$bureau_score, ch$grace_days
    )
    do.call(rbind, lapply(sort(unique(ch$scenario_id)), function(scen) {
      tr <- ch$scenario_id == scen
      prev <- mean(ch$label[tr])
      rate_flag <- mean(ch$label[tr & ch_flag])
      rate_no <- mean(ch$label[tr & !ch_flag])
      te <- evaluation_test[evaluation_test$scenario_id == scen, ]
      te_flag <- dgp_interaction_flag(
        te$utilization_ratio, te$bureau_score, te$grace_days
      )
      rbind(
        data.frame(
          scenario_id = scen, model = "null", variant = "code0",
          horizon = h, loan_id = te$loan_id, prob = prev,
          stringsAsFactors = FALSE
        ),
        data.frame(
          scenario_id = scen, model = "flag_only", variant = "code0",
          horizon = h, loan_id = te$loan_id,
          prob = ifelse(te_flag, rate_flag, rate_no),
          stringsAsFactors = FALSE
        )
      )
    }))
  }))
}

extract_binary_predictions <- function(fit_branches) {
  do.call(rbind, lapply(fit_branches, function(branch) {
    do.call(rbind, lapply(branch, function(fit) {
      data.frame(
        scenario_id = fit$scenario_id,
        model = fit$model,
        variant = fit$variant,
        horizon = fit$horizon,
        loan_id = fit$predictions$loan_id,
        prob = fit$predictions$prob,
        stringsAsFactors = FALSE
      )
    }))
  }))
}

assemble_predictions <- function(fits_logistic, fits_xgboost_binary,
                                 survival_predictions, evaluation_test,
                                 params, survival_crude_predictions = NULL,
                                 oracle_crude = NULL,
                                 binary_datasets_all = NULL) {
  binary_lr <- extract_binary_predictions(fits_logistic)
  binary_xb <- extract_binary_predictions(fits_xgboost_binary)

  survival <- survival_predictions
  survival$variant <- "n/a"
  survival <- survival[, c("scenario_id", "model", "variant", "horizon", "loan_id", "prob")]
  if (!is.null(survival_crude_predictions)) {
    crude <- survival_crude_predictions
    crude$variant <- "n/a"
    crude <- crude[, c("scenario_id", "model", "variant", "horizon", "loan_id", "prob")]
    survival <- rbind(survival, crude)
  }

  oracle <- do.call(rbind, lapply(params$horizons, function(h) {
    data.frame(
      scenario_id = evaluation_test$scenario_id,
      model = "oracle",
      variant = "n/a",
      horizon = h,
      loan_id = evaluation_test$loan_id,
      prob = 1 - evaluation_test[[paste0("oracle_S_", h)]],
      stringsAsFactors = FALSE
    )
  }))

  if (!is.null(oracle_crude)) {
    test_keys <- paste(evaluation_test$scenario_id, evaluation_test$loan_id)
    oracle_crude <- oracle_crude[
      paste(oracle_crude$scenario_id, oracle_crude$loan_id) %in% test_keys, ]
    oracle_crude_long <- do.call(rbind, lapply(params$horizons, function(h) {
      data.frame(
        scenario_id = oracle_crude$scenario_id,
        model = "oracle_crude",
        variant = "n/a",
        horizon = h,
        loan_id = oracle_crude$loan_id,
        prob = oracle_crude[[paste0("oracle_CIF_", h)]],
        stringsAsFactors = FALSE
      )
    }))
    survival <- rbind(survival, oracle_crude_long)
  }

  benchmarks <- NULL
  if (!is.null(binary_datasets_all)) {
    benchmarks <- benchmark_predictions(
      binary_datasets_all, evaluation_test, params
    )
    survival <- rbind(survival, benchmarks)
  }

  assembled <- rbind(binary_lr, binary_xb, survival, oracle)
  rownames(assembled) <- NULL
  validate_predictions(assembled, evaluation_test, params)
  assembled
}

validate_predictions <- function(predictions, evaluation_test, params) {
  if (any(!is.finite(predictions$prob)) ||
      any(predictions$prob < 0 | predictions$prob > 1)) {
    stop("predicted probabilities outside [0, 1]", call. = FALSE)
  }
  test_keys <- paste(evaluation_test$scenario_id, evaluation_test$loan_id)
  pred_keys <- paste(predictions$scenario_id, predictions$loan_id)
  if (!all(pred_keys %in% test_keys)) {
    stop("predictions contain loans outside the evaluation test split", call. = FALSE)
  }
  # Every applicable (scenario, model, variant, horizon) group must
  # score the full shared test population for its scenario -- no
  # per-model exclusion.
  combos <- model_variant_combos()
  expected <- expand.grid(
    scenario_id = unique(evaluation_test$scenario_id),
    combo_id = seq_len(nrow(combos)),
    horizon = params$horizons,
    stringsAsFactors = FALSE
  )
  expected$model <- combos$model[expected$combo_id]
  expected$variant <- combos$variant[expected$combo_id]
  count_key <- function(scenario_id, model, variant, horizon) {
    paste(scenario_id, model, variant, horizon, sep = "|")
  }
  counts <- table(count_key(
    predictions$scenario_id, predictions$model,
    predictions$variant, predictions$horizon
  ))
  exp_keys <- count_key(expected$scenario_id, expected$model,
                        expected$variant, expected$horizon)
  exp_n <- table(evaluation_test$scenario_id)[expected$scenario_id]
  vals <- counts[exp_keys]
  if (anyNA(vals) || any(vals != exp_n)) {
    bad <- expected[which(is.na(vals) | vals != exp_n)[1], ]
    stop("group sizes do not match the full shared test population ",
         "(first bad: scenario ", bad$scenario_id, " model ", bad$model,
         " variant ", bad$variant, " horizon ", bad$horizon, ")",
         call. = FALSE)
  }
  invisible(predictions)
}

make_eval_truth <- function(evaluation_test, horizons) {
  do.call(rbind, lapply(horizons, function(h) {
    data.frame(
      scenario_id = evaluation_test$scenario_id,
      loan_id = evaluation_test$loan_id,
      horizon = h,
      y = as.integer(
        evaluation_test$event_status == "default" & evaluation_test$event_time <= h
      ),
      stringsAsFactors = FALSE
    )
  }))
}

ks_statistic <- function(y, score) {
  pos <- y == 1L
  n_pos <- sum(pos); n_neg <- sum(!pos)
  if (n_pos == 0L || n_neg == 0L) return(NA_real_)
  ord <- order(-score)
  ys <- y[ord]; ss <- score[ord]
  # Evaluate TPR-FPR at the end of each distinct-score group.
  group_end <- which(c(ss[-length(ss)] != ss[-1], TRUE))
  tpr <- cumsum(ys == 1L)[group_end] / n_pos
  fpr <- cumsum(ys == 0L)[group_end] / n_neg
  max(tpr - fpr)
}

brier_score <- function(y, prob) mean((prob - y)^2)

# Lift at a fixed approval fraction: prevalence among the top-scored
# fraction divided by overall prevalence (decision-relevant, sensitive
# to top-tail ranking where AUC is not).
lift_at_fraction <- function(y, prob, frac = 0.1) {
  k <- max(1L, ceiling(frac * length(y)))
  top <- order(-prob)[seq_len(k)]
  mean(y[top]) / mean(y)
}

log_loss_score <- function(y, prob) {
  p <- pmin(pmax(prob, 1e-15), 1 - 1e-15)
  -mean(y * log(p) + (1 - y) * log(1 - p))
}

# Calibration intercept/slope from glm(y ~ logit(p)), plus Brier after
# an intercept-only prior correction shifting logit(p) so the mean
# predicted probability equals the observed prevalence (diagnostic:
# removes the base-rate component of Brier; uses test labels, so it is
# an upper bound on deployable recalibration gains -- issue #5).
calibration_stats <- function(y, prob) {
  p <- pmin(pmax(prob, 1e-6), 1 - 1e-6)
  lp <- stats::qlogis(p)
  prevalence <- mean(y)
  fit <- tryCatch(
    suppressWarnings(stats::glm(y ~ lp, family = stats::binomial())),
    error = function(e) NULL
  )
  calib_intercept <- if (is.null(fit)) NA_real_ else unname(coef(fit)[1])
  calib_slope <- if (is.null(fit)) NA_real_ else unname(coef(fit)[2])

  brier_recal <- NA_real_
  if (prevalence > 0 && prevalence < 1) {
    shift <- tryCatch(
      stats::uniroot(
        function(d) mean(stats::plogis(lp + d)) - prevalence,
        interval = c(-10, 10), tol = 1e-8
      )$root,
      error = function(e) NA_real_
    )
    if (!is.na(shift)) {
      brier_recal <- mean((stats::plogis(lp + shift) - y)^2)
    }
  }
  list(
    calib_intercept = calib_intercept,
    calib_slope = calib_slope,
    brier_recal = brier_recal
  )
}

# Paired AUC contrasts across scenario x horizon groups (the unit at
# which models share identical ground truth), overall and by
# nonlinearity level. Used by the results/conclusion reports.
paired_auc_differences <- function(metrics, params) {
  get_auc <- function(model, variant, scenario_id, horizon) {
    vals <- metrics$auc[
      metrics$model == model & metrics$variant == variant &
        metrics$scenario_id == scenario_id & metrics$horizon == horizon]
    if (length(vals) != 1L) stop("paired contrast lookup failed", call. = FALSE)
    vals
  }
  contrasts <- list(
    c("xgboost_binary", "code0", "coxph", "n/a",
      "XGB binary (code0) - CoxPH"),
    c("coxph", "n/a", "logistic_regression", "code0",
      "CoxPH - LR (code0)"),
    c("xgboost_survival", "n/a", "xgboost_binary", "code0",
      "XGB survival - XGB binary (code0)"),
    c("xgboost_survival", "n/a", "coxph", "n/a",
      "XGB survival - CoxPH"),
    c("xgboost_binary", "code0", "logistic_regression", "code0",
      "XGB binary (code0) - LR (code0)"),
    c("coxph_crude", "n/a", "coxph", "n/a",
      "CoxPH crude (CIF) - CoxPH net"),
    c("xgboost_survival_crude", "n/a", "xgboost_survival", "n/a",
      "XGB survival crude (CIF) - XGB survival net"),
    c("coxph_crude", "n/a", "xgboost_binary", "code0",
      "CoxPH crude (CIF) - XGB binary (code0)"),
    c("xgboost_survival_crude", "n/a", "xgboost_binary", "code0",
      "XGB survival crude (CIF) - XGB binary (code0)")
  )
  pairs <- expand.grid(
    scenario_id = unique(metrics$scenario_id),
    horizon = params$horizons,
    stringsAsFactors = FALSE
  )
  level_of <- metrics$nonlinearity_level[match(pairs$scenario_id, metrics$scenario_id)]
  do.call(rbind, lapply(contrasts, function(ct) {
    d <- mapply(
      function(s, h) get_auc(ct[1], ct[2], s, h) - get_auc(ct[3], ct[4], s, h),
      pairs$scenario_id, pairs$horizon
    )
    data.frame(
      contrast = ct[5],
      mean_diff = mean(d),
      sd_diff = sd(d),
      wins = sum(d > 0),
      n_pairs = length(d),
      diff_none = mean(d[level_of == "none"]),
      diff_moderate = mean(d[level_of == "moderate"]),
      diff_strong = mean(d[level_of == "strong"]),
      stringsAsFactors = FALSE
    )
  }))
}

# Metrics restricted to a subset of origination months (e.g. the late,
# unseasoned test vintages), per scenario -- the same shared-population
# machinery as compute_metrics() on the filtered evaluation test split.
compute_subset_metrics <- function(predictions, evaluation_test, scenario_grid,
                                   params, months, horizons) {
  ev_sub <- evaluation_test[evaluation_test$origination_month %in% months, ]
  keys <- paste(ev_sub$scenario_id, ev_sub$loan_id)
  pred_sub <- predictions[
    predictions$horizon %in% horizons &
      paste(predictions$scenario_id, predictions$loan_id) %in% keys, ]
  params_sub <- params
  params_sub$horizons <- horizons
  compute_metrics(pred_sub, ev_sub, scenario_grid, params_sub)
}

compute_metrics <- function(predictions, evaluation_test, scenario_grid, params) {
  truth <- make_eval_truth(evaluation_test, params$horizons)
  scored <- merge(
    predictions, truth,
    by = c("scenario_id", "loan_id", "horizon"), sort = FALSE
  )
  if (nrow(scored) != nrow(predictions) || anyNA(scored$y)) {
    stop("prediction/truth merge mismatch: every prediction needs a ",
         "Month-84 ground-truth row", call. = FALSE)
  }

  combos <- model_variant_combos()
  expected <- expand.grid(
    scenario_id = scenario_grid$scenario_id,
    combo_id = seq_len(nrow(combos)),
    horizon = params$horizons,
    stringsAsFactors = FALSE
  )

  rows <- lapply(seq_len(nrow(expected)), function(i) {
    combo <- combos[expected$combo_id[i], ]
    s <- scored[
      scored$scenario_id == expected$scenario_id[i] &
        scored$model == combo$model &
        scored$variant == combo$variant &
        scored$horizon == expected$horizon[i], ]
    if (nrow(s) == 0L) {
      stop("no predictions for scenario ", expected$scenario_id[i],
           " model ", combo$model, " variant ", combo$variant,
           " horizon ", expected$horizon[i], call. = FALSE)
    }
    calib <- calibration_stats(s$y, s$prob)
    prevalence <- mean(s$y)
    data.frame(
      scenario_id = expected$scenario_id[i],
      censoring_rate = scenario_grid$censoring_rate[
        scenario_grid$scenario_id == expected$scenario_id[i]],
      nonlinearity_level = scenario_grid$nonlinearity_level[
        scenario_grid$scenario_id == expected$scenario_id[i]],
      model = combo$model,
      variant = combo$variant,
      horizon = expected$horizon[i],
      n = nrow(s),
      prevalence = prevalence,
      mean_pred = mean(s$prob),
      auc = auc_rank(s$y, s$prob),
      ks = ks_statistic(s$y, s$prob),
      brier = brier_score(s$y, s$prob),
      brier_recal = calib$brier_recal,
      null_brier = prevalence * (1 - prevalence),
      log_loss = log_loss_score(s$y, s$prob),
      calib_intercept = calib$calib_intercept,
      calib_slope = calib$calib_slope,
      lift10 = lift_at_fraction(s$y, s$prob, 0.1),
      stringsAsFactors = FALSE
    )
  })
  out <- do.call(rbind, rows)
  out$model <- factor(out$model, levels = MODEL_ORDER)
  out <- out[order(out$scenario_id, out$model, out$horizon, out$variant), ]
  out$model <- as.character(out$model)
  rownames(out) <- NULL
  out
}

# Paired DeLong/Brier intervals per scenario-replicate x horizon
# for the prespecified contrasts (R/intervals.R). Loan-level SEs
# within replicate; factorial_summary() aggregates over replicates
# and cells (issue #6).
compute_sim_intervals <- function(predictions, evaluation_test, params) {
  contrasts <- interval_contrasts()
  scenarios <- sort(unique(evaluation_test$scenario_id))
  rows <- list(); k <- 0L
  for (scen in scenarios) {
    ev <- evaluation_test[evaluation_test$scenario_id == scen, ]
    for (h in params$horizons) {
      y <- as.integer(ev$event_status == "default" & ev$event_time <= h)
      get_prob <- function(model, variant) {
        sub <- predictions[
          predictions$scenario_id == scen & predictions$model == model &
            predictions$variant == variant & predictions$horizon == h, ]
        if (nrow(sub) == 0L) {
          stop("no predictions for ", scen, " ", model, " ", variant,
               " h=", h, call. = FALSE)
        }
        sub$prob[match(ev$loan_id, sub$loan_id)]
      }
      for (i in seq_len(nrow(contrasts))) {
        ct <- contrasts[i, ]
        iv <- paired_interval_numeric(
          y,
          get_prob(ct$model_a, ct$variant_a),
          get_prob(ct$model_b, ct$variant_b)
        )
        k <- k + 1L
        rows[[k]] <- data.frame(
          scenario_id = scen, contrast = ct$contrast, horizon = h,
          n = length(y), prevalence = mean(y), iv,
          stringsAsFactors = FALSE
        )
      }
    }
  }
  out <- do.call(rbind, rows)
  rownames(out) <- NULL
  out
}

# Standalone population assertion (issue #1): reruns whenever
# all_predictions or evaluation_test_all changes, so a stale or
# misaligned prediction store cannot pass silently into metrics.
check_predictions_population <- function(predictions, evaluation_test, params) {
  validate_predictions(predictions, evaluation_test, params)
  TRUE
}

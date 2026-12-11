# Phase B Step 13: split -> labels -> models -> Breslow -> metrics on
# real (Lending Club) data, as separate real_* targets. Reuses the
# generic machinery from Phase A where the schema matches (Breslow
# estimator, XGBoost tuning helpers, AUC/KS/Brier) and adds real-data
# specifics: cohort split by issue month, real feature engineering
# (grade/FICO/income/DTI/purpose/int-rate, train-median imputation,
# purpose dummies), a 200k deterministic training subsample for tuning
# feasibility (test split always scored in full), and loan-order-aligned
# metric computation (no giant merge).

split_real_views <- function(training, evaluation, params) {
  if (!identical(training$loan_id, evaluation$loan_id) ||
      !identical(training$origination_month, evaluation$origination_month)) {
    stop("real views are not loan-aligned (training vs evaluation order differs)",
         call. = FALSE)
  }
  is_train <- training$origination_month <= params$train_cohort_max_idx
  is_test <- training$origination_month >= params$test_cohort_min_idx &
    training$origination_month <= params$test_cohort_max_idx
  if (any(is_train & is_test)) stop("real split cohorts overlap", call. = FALSE)
  subset_view <- function(df, rows) {
    out <- df[rows, ]
    rownames(out) <- NULL
    out
  }
  list(
    train_training = subset_view(training, is_train),
    test_training = subset_view(training, is_test),
    train_evaluation = subset_view(evaluation, is_train),
    test_evaluation = subset_view(evaluation, is_test)
  )
}

extract_real_split <- function(split_list, view = c("training", "evaluation"),
                               part = c("train", "test")) {
  view <- match.arg(view); part <- match.arg(part)
  split_list[[paste0(part, "_", view)]]
}

sample_real_train <- function(train_data, params) {
  n <- min(params$train_sample_n, nrow(train_data))
  set.seed(params$sample_seed)
  idx <- sort(sample.int(nrow(train_data), n))
  out <- train_data[idx, ]
  rownames(out) <- NULL
  out
}

real_numeric_features <- function(data) {
  safe_log <- function(x) ifelse(is.finite(x) & x > 0, log(x), NA_real_)
  data.frame(
    log_loan_amnt = safe_log(data$amount_limit),
    log_funded = safe_log(data$amount_lend),
    utilization_capped = pmin(data$utilization_ratio, 1),
    installments = data$installments,
    grade_num = data$grade_num,
    sub_grade_num = data$sub_grade_num,
    fico_mid = data$fico_mid,
    log_annual_inc = safe_log(data$annual_inc),
    dti = data$dti,
    int_rate = data$int_rate,
    emp_length_years = data$emp_length_years
  )
}

real_feature_matrices <- function(train_data, test_data) {
  train_num <- real_numeric_features(train_data)
  test_num <- real_numeric_features(test_data)
  medians <- vapply(train_num, function(x) median(x, na.rm = TRUE), numeric(1))
  for (nm in colnames(train_num)) {
    train_num[[nm]][is.na(train_num[[nm]])] <- medians[[nm]]
    test_num[[nm]][is.na(test_num[[nm]])] <- medians[[nm]]
  }

  purpose_train <- ifelse(is.na(train_data$purpose), "__missing__", train_data$purpose)
  purpose_test <- ifelse(is.na(test_data$purpose), "__missing__", test_data$purpose)
  levels_purpose <- sort(unique(purpose_train))
  dummy_cols <- levels_purpose[-1]
  make_dummies <- function(purpose) {
    if (length(dummy_cols) == 0L) return(data.frame(row.names = seq_along(purpose)))
    do.call(cbind, lapply(dummy_cols, function(lv) {
      stats::setNames(
        data.frame(as.numeric(purpose == lv)),
        paste0("purpose_", gsub("[^A-Za-z0-9_]", "_", lv))
      )
    }))
  }

  train_X <- as.matrix(cbind(train_num, make_dummies(purpose_train)))
  test_X <- as.matrix(cbind(test_num, make_dummies(purpose_test)))
  storage.mode(train_X) <- "double"; storage.mode(test_X) <- "double"
  list(
    train = train_X, test = test_X,
    feature_cols = colnames(train_X),
    medians = medians, purpose_levels = levels_purpose
  )
}

make_real_binary_labels <- function(train_data, horizon, variant = c("exclude", "code0")) {
  variant <- match.arg(variant)
  is_default_by_h <- train_data$event_status == "default" &
    train_data$event_time <= horizon
  is_ambiguous <- train_data$event_time <= horizon &
    train_data$event_status %in% c("prepaid", "censored")
  keep <- if (variant == "exclude") !is_ambiguous else rep(TRUE, nrow(train_data))
  list(
    keep = keep,
    label = as.integer(is_default_by_h[keep]),
    horizon = horizon, variant = variant
  )
}

real_tune_grid <- function() {
  expand.grid(eta = c(0.05, 0.10), max_depth = c(3L, 4L), lambda = 1,
              stringsAsFactors = FALSE)
}

tune_xgb_generic <- function(X, y, folds, objective, eval_metric,
                             maximize, max_nrounds = 300L) {
  grid <- real_tune_grid()
  n_folds <- max(folds)
  tuning <- do.call(rbind, lapply(seq_len(nrow(grid)), function(i) {
    cfg <- grid[i, ]
    fold_score <- numeric(n_folds); fold_best <- integer(n_folds)
    for (k in seq_len(n_folds)) {
      tr_idx <- folds != k; va_idx <- folds == k
      dtr <- xgboost::xgb.DMatrix(X[tr_idx, , drop = FALSE], label = y[tr_idx])
      dva <- xgboost::xgb.DMatrix(X[va_idx, , drop = FALSE], label = y[va_idx])
      fit <- xgboost::xgb.train(
        params = xgb_base_params(objective, eval_metric, cfg),
        data = dtr, nrounds = max_nrounds,
        evals = list(val = dva), early_stopping_rounds = 30L, verbose = 0
      )
      fold_best[k] <- xgb_best_iteration(fit, maximize = maximize)
      log_df <- xgb_eval_log(fit)
      metric_col <- grep("auc|nloglik", colnames(log_df), value = TRUE)[1]
      fold_score[k] <- if (maximize) {
        max(log_df[[metric_col]])
      } else {
        min(log_df[[metric_col]])
      }
    }
    data.frame(
      eta = cfg$eta, max_depth = cfg$max_depth, lambda = cfg$lambda,
      score = mean(fold_score), median_best_iteration = median(fold_best)
    )
  }))
  best_row <- if (maximize) which.max(tuning$score) else which.min(tuning$score)
  final_rounds <- max(10L, round(tuning$median_best_iteration[best_row]))
  final_fit <- xgboost::xgb.train(
    params = xgb_base_params(objective, eval_metric, grid[best_row, ]),
    data = xgboost::xgb.DMatrix(X, label = y),
    nrounds = final_rounds, verbose = 0
  )
  list(fit = final_fit, best_params = grid[best_row, ],
       final_rounds = final_rounds, tuning = tuning)
}

fit_real_logistic_all <- function(sampled_train, test_data, real_params, plan_params) {
  feats <- real_feature_matrices(sampled_train, test_data)
  out <- list()
  for (h in plan_params$horizons) {
    for (variant in c("exclude", "code0")) {
      lab <- make_real_binary_labels(sampled_train, h, variant)
      train_df <- data.frame(feats$train[lab$keep, , drop = FALSE], label = lab$label)
      fit <- stats::glm(label ~ ., data = train_df, family = stats::binomial())
      coefs <- stats::coef(fit)
      coefs[is.na(coefs)] <- 0
      probs <- as.numeric(plogis(
        feats$test %*% coefs[colnames(feats$test)] + coefs[["(Intercept)"]]
      ))
      out[[paste0("h", h, "_", variant)]] <- list(
        model = "logistic_regression", horizon = h, variant = variant,
        coefficients = coefs,
        predictions = data.frame(loan_id = test_data$loan_id, prob = probs)
      )
    }
  }
  out
}

fit_real_xgboost_binary_all <- function(sampled_train, test_data, real_params, plan_params) {
  feats <- real_feature_matrices(sampled_train, test_data)
  folds <- make_group_folds(sampled_train$origination_month, 3L)
  out <- list()
  for (h in plan_params$horizons) {
    for (variant in c("exclude", "code0")) {
      lab <- make_real_binary_labels(sampled_train, h, variant)
      tuned <- tune_xgb_generic(
        feats$train[lab$keep, , drop = FALSE], lab$label, folds[lab$keep],
        objective = "binary:logistic", eval_metric = "auc", maximize = TRUE
      )
      probs <- as.numeric(predict(
        tuned$fit,
        xgboost::xgb.DMatrix(feats$test)
      ))
      out[[paste0("h", h, "_", variant)]] <- list(
        model = "xgboost_binary", horizon = h, variant = variant,
        fit = tuned$fit, best_params = tuned$best_params,
        final_rounds = tuned$final_rounds, tuning = tuned$tuning,
        predictions = data.frame(loan_id = test_data$loan_id, prob = probs)
      )
    }
  }
  out
}

fit_real_coxph <- function(sampled_train, test_data, real_params) {
  feats <- real_feature_matrices(sampled_train, test_data)
  df <- data.frame(
    feats$train,
    event_time = sampled_train$event_time,
    event_indicator = sampled_train$event_indicator
  )
  fit <- survival::coxph(
    survival::Surv(event_time, event_indicator) ~ ., data = df
  )
  list(model = "coxph", fit = fit, feature_cols = feats$feature_cols,
       purpose_levels = feats$purpose_levels, medians = feats$medians)
}

fit_real_xgboost_survival <- function(sampled_train, test_data, real_params) {
  feats <- real_feature_matrices(sampled_train, test_data)
  y_surv <- ifelse(sampled_train$event_indicator == 1L,
                   sampled_train$event_time, -sampled_train$event_time)
  folds <- make_group_folds(sampled_train$origination_month, 3L)
  tuned <- tune_xgb_generic(
    feats$train, y_surv, folds,
    objective = "survival:cox", eval_metric = "cox-nloglik", maximize = FALSE
  )
  list(model = "xgboost_survival", fit = tuned$fit,
       best_params = tuned$best_params, final_rounds = tuned$final_rounds,
       tuning = tuned$tuning, feature_cols = feats$feature_cols,
       purpose_levels = feats$purpose_levels, medians = feats$medians)
}

real_survival_eta <- function(fit_result, sampled_train, data) {
  feats <- real_feature_matrices(sampled_train, data)
  X <- feats$test
  if (fit_result$model == "coxph") {
    loadNamespace("survival")
    newdf <- as.data.frame(X)
    as.numeric(stats::predict(fit_result$fit, newdata = newdf, type = "lp"))
  } else {
    pred <- as.numeric(predict(
      fit_result$fit, xgboost::xgb.DMatrix(X), output_margin = TRUE
    ))
    if (any(!is.finite(pred)) || any(pred <= 0)) {
      stop("xgboost survival predictions expected positive hazard ratios",
           call. = FALSE)
    }
    log(pred)
  }
}

predict_real_survival <- function(fit_result, sampled_train, test_data,
                                  real_params, plan_params) {
  eta_train <- real_survival_eta(fit_result, sampled_train, sampled_train)
  eta_test <- real_survival_eta(fit_result, sampled_train, test_data)
  cumhaz0 <- breslow_cumhaz(
    sampled_train$event_time, sampled_train$event_indicator,
    eta_train, plan_params$horizons
  )
  prob_mat <- 1 - exp(-outer(exp(eta_test), cumhaz0))
  data.frame(
    model = fit_result$model,
    loan_id = rep(test_data$loan_id, times = length(plan_params$horizons)),
    horizon = rep(plan_params$horizons, each = nrow(test_data)),
    prob = as.numeric(prob_mat),
    stringsAsFactors = FALSE
  )
}

metric_group <- function(y, prob) {
  cal <- calibration_stats(y, prob)
  prevalence <- mean(y)
  data.frame(
    n = length(y), prevalence = prevalence,
    mean_pred = mean(prob),
    auc = auc_rank(y, prob), ks = ks_statistic(y, prob),
    brier = brier_score(y, prob),
    brier_recal = cal$brier_recal,
    null_brier = prevalence * (1 - prevalence),
    log_loss = log_loss_score(y, prob),
    calib_intercept = cal$calib_intercept,
    calib_slope = cal$calib_slope
  )
}

compute_real_metrics <- function(logistic_fits, xgboost_fits, coxph_predictions,
                                 xgboost_survival_predictions, evaluation_test,
                                 real_params, plan_params,
                                 coxph_crude_predictions = NULL,
                                 xgboost_survival_crude_predictions = NULL) {
  if (!identical(evaluation_test$origination_month,
                 sort(evaluation_test$origination_month)) &&
      anyDuplicated(evaluation_test$loan_id)) {
    stop("evaluation test loan_ids are not unique", call. = FALSE)
  }
  truth_at <- function(h) {
    as.integer(evaluation_test$event_status == "default" &
                 evaluation_test$event_time <= h)
  }
  aligned_prob <- function(pred_df) {
    idx <- match(evaluation_test$loan_id, pred_df$loan_id)
    if (anyNA(idx)) stop("prediction loan_id missing from evaluation test", call. = FALSE)
    pred_df$prob[idx]
  }
  rows <- list(); k <- 0L
  add_row <- function(model, variant, horizon, prob) {
    k <<- k + 1L
    rows[[k]] <<- data.frame(
      model = model, variant = variant, horizon = horizon,
      metric_group(truth_at(horizon), aligned_prob(
        data.frame(loan_id = evaluation_test$loan_id, prob = prob)
      )),
      stringsAsFactors = FALSE
    )
  }
  for (fit in logistic_fits) {
    add_row("logistic_regression", fit$variant, fit$horizon, fit$predictions$prob)
  }
  for (fit in xgboost_fits) {
    add_row("xgboost_binary", fit$variant, fit$horizon, fit$predictions$prob)
  }
  for (mdl in c("coxph", "xgboost_survival")) {
    preds <- if (mdl == "coxph") coxph_predictions else xgboost_survival_predictions
    for (h in plan_params$horizons) {
      sub <- preds[preds$horizon == h, ]
      add_row(mdl, "n/a", h, sub$prob[match(evaluation_test$loan_id, sub$loan_id)])
    }
  }
  crude_sets <- list(
    coxph_crude = coxph_crude_predictions,
    xgboost_survival_crude = xgboost_survival_crude_predictions
  )
  for (mdl in names(crude_sets)) {
    preds <- crude_sets[[mdl]]
    if (is.null(preds)) next
    for (h in plan_params$horizons) {
      sub <- preds[preds$horizon == h, ]
      add_row(mdl, "n/a", h, sub$prob[match(evaluation_test$loan_id, sub$loan_id)])
    }
  }
  out <- do.call(rbind, rows)
  rownames(out) <- NULL
  out
}

compute_real_intervals <- function(logistic_fits, xgboost_fits, coxph_predictions,
                                   xgboost_survival_predictions,
                                   coxph_crude_predictions,
                                   xgboost_survival_crude_predictions,
                                   evaluation_test, real_params, plan_params) {
  get_binary_prob <- function(fits, variant, horizon) {
    fit <- fits[[paste0("h", horizon, "_", variant)]]
    if (is.null(fit)) stop("missing binary fit h=", horizon, " variant=", variant, call. = FALSE)
    fit$predictions$prob[match(evaluation_test$loan_id, fit$predictions$loan_id)]
  }
  get_survival_prob <- function(preds, horizon) {
    sub <- preds[preds$horizon == horizon, ]
    sub$prob[match(evaluation_test$loan_id, sub$loan_id)]
  }
  get_prob <- function(model, variant, horizon) {
    if (model == "logistic_regression") return(get_binary_prob(logistic_fits, variant, horizon))
    if (model == "xgboost_binary") return(get_binary_prob(xgboost_fits, variant, horizon))
    if (model == "coxph") return(get_survival_prob(coxph_predictions, horizon))
    if (model == "xgboost_survival") return(get_survival_prob(xgboost_survival_predictions, horizon))
    if (model == "coxph_crude") return(get_survival_prob(coxph_crude_predictions, horizon))
    if (model == "xgboost_survival_crude") {
      return(get_survival_prob(xgboost_survival_crude_predictions, horizon))
    }
    stop("unknown model in contrasts: ", model, call. = FALSE)
  }
  contrasts <- interval_contrasts()
  combo_keys <- unique(c(
    paste(contrasts$model_a, contrasts$variant_a),
    paste(contrasts$model_b, contrasts$variant_b)
  ))
  rows <- do.call(rbind, lapply(seq_along(plan_params$horizons), function(hi) {
    h <- plan_params$horizons[hi]
    y <- as.integer(evaluation_test$event_status == "default" &
                      evaluation_test$event_time <= h)
    prob_of <- list()
    for (ck in combo_keys) {
      parts <- strsplit(ck, " ", fixed = TRUE)[[1]]
      prob_of[[ck]] <- get_prob(parts[1], parts[2], h)
    }
    prob_mat <- do.call(cbind, prob_of)
    # Paired loan bootstrap for KS (issue #27): one resample set per
    # horizon, reused across contrasts.
    boot <- ks_bootstrap(
      y, prob_mat, B = 500L,
      seed = plan_params$base_seed + hi
    )
    point_ks <- boot$point
    names(point_ks) <- combo_keys
    do.call(rbind, lapply(seq_len(nrow(contrasts)), function(i) {
      ct <- contrasts[i, ]
      ka <- paste(ct$model_a, ct$variant_a)
      kb <- paste(ct$model_b, ct$variant_b)
      iv <- paired_interval_numeric(y, prob_of[[ka]], prob_of[[kb]])
      d_boot <- boot$boot[, ka] - boot$boot[, kb]
      data.frame(
        contrast = ct$contrast, horizon = h, n = length(y),
        prevalence = mean(y), iv,
        ks_a = unname(point_ks[ka]), ks_b = unname(point_ks[kb]),
        ks_diff = unname(point_ks[ka] - point_ks[kb]),
        ks_se = stats::sd(d_boot, na.rm = TRUE),
        ks_lo = unname(stats::quantile(d_boot, 0.025, na.rm = TRUE)),
        ks_hi = unname(stats::quantile(d_boot, 0.975, na.rm = TRUE)),
        stringsAsFactors = FALSE
      )
    }))
  }))
  rownames(rows) <- NULL
  rows
}

real_slice_metrics <- function(logistic_fits, xgboost_fits, coxph_predictions,
                               xgboost_survival_predictions, evaluation_test,
                               real_params, plan_params, months, horizons,
                               coxph_crude_predictions = NULL,
                               xgboost_survival_crude_predictions = NULL) {
  cohort <- evaluation_test$origination_month %in% months
  ev_sub <- evaluation_test[cohort, ]
  truth_at <- function(h) {
    as.integer(ev_sub$event_status == "default" & ev_sub$event_time <= h)
  }
  aligned <- function(pred_df, horizon) {
    sub <- pred_df[pred_df$horizon == horizon, ]
    sub$prob[match(ev_sub$loan_id, sub$loan_id)]
  }
  aligned_binary <- function(fit) {
    fit$predictions$prob[match(ev_sub$loan_id, fit$predictions$loan_id)]
  }
  rows <- list(); k <- 0L
  add <- function(model, variant, horizon, prob) {
    k <<- k + 1L
    rows[[k]] <<- data.frame(model = model, variant = variant, horizon = horizon,
                             metric_group(truth_at(horizon), prob),
                             stringsAsFactors = FALSE)
  }
  for (fit in logistic_fits) {
    if (fit$horizon %in% horizons) {
      add("logistic_regression", fit$variant, fit$horizon, aligned_binary(fit))
    }
  }
  for (fit in xgboost_fits) {
    if (fit$horizon %in% horizons) {
      add("xgboost_binary", fit$variant, fit$horizon, aligned_binary(fit))
    }
  }
  for (h in horizons) {
    add("coxph", "n/a", h, aligned(coxph_predictions, h))
    add("xgboost_survival", "n/a", h, aligned(xgboost_survival_predictions, h))
  }
  crude_sets <- list(
    coxph_crude = coxph_crude_predictions,
    xgboost_survival_crude = xgboost_survival_crude_predictions
  )
  for (mdl in names(crude_sets)) {
    if (is.null(crude_sets[[mdl]])) next
    for (h in horizons) {
      add(mdl, "n/a", h, aligned(crude_sets[[mdl]], h))
    }
  }
  out <- do.call(rbind, rows)
  rownames(out) <- NULL
  out
}

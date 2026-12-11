# Phase A Step 7: fit the 4-model comparison grid, per scenario.
#   LR (binary, per horizon x variant)   | CoxPH (survival, once)
#   XGB binary:logistic (per horizon x  | XGB survival:cox (once)
#   variant)
# Binary models fit on Step-6 binary datasets (training view, train
# split) and predict the test split's loans (features only). Survival
# models fit once on the full censored training-view train split.
# The two XGBoost variants are tuned INDEPENDENTLY: separate grouped
# CV searches (folds = origination-month groups, month %% 3), separate
# objectives/metrics. Step 8 converts survival fits to probabilities.
#
# Features (origination-time only, same allowlist for all 4 models;
# oracle_S_* and all DGP-internal columns are excluded by construction):
# log amount_limit, utilization, installments, grace_days,
# bureau_score, int_rate, log credit_card_spend. Log transforms match
# the DGP's log-amount effects.

# log_amount_lend dropped in DGP v3 (issue #3/#7): it is an exact
# combination of log_amount_limit + log(utilization) and penalised
# the unpenalized linear arms through collinearity.
MODEL_FEATURES <- c(
  "log_amount_limit", "utilization_ratio",
  "installments", "grace_days", "bureau_score", "int_rate",
  "log_credit_card_spend"
)

make_features <- function(data) {
  if (any(data$amount_limit <= 0) || any(data$credit_card_spend <= 0)) {
    stop("amounts must be positive for log transforms", call. = FALSE)
  }
  data.frame(
    log_amount_limit = log(data$amount_limit),
    utilization_ratio = data$utilization_ratio,
    installments = data$installments,
    grace_days = data$grace_days,
    bureau_score = data$bureau_score,
    int_rate = data$int_rate,
    log_credit_card_spend = log(data$credit_card_spend)
  )
}

auc_rank <- function(y, score) {
  pos <- y == 1L
  n_pos <- sum(pos); n_neg <- sum(!pos)
  if (n_pos == 0L || n_neg == 0L) return(NA_real_)
  (sum(rank(score)[pos]) - n_pos * (n_pos + 1) / 2) / (n_pos * n_neg)
}

# Contiguous origination-month blocks (issue #6.4): tuning folds are
# consecutive vintage blocks, mimicking the forward-in-time OOT
# deployment regime. Previously folds were interleaved
# ((month - 1) %% n_folds) + 1, mixing early/late vintages in every
# fold while label rates vary strongly by vintage.
make_group_folds <- function(origination_month, n_folds = 3L) {
  months <- sort(unique(origination_month))
  if (length(months) < n_folds) {
    stop("fewer distinct origination months than CV folds", call. = FALSE)
  }
  fold_of <- pmin(
    n_folds,
    ceiling(seq_along(months) * n_folds / length(months))
  )
  fold_of[match(origination_month, months)]
}

xgb_tune_grid <- function() {
  expand.grid(
    eta = c(0.05, 0.10),
    max_depth = c(3L, 4L),
    lambda = c(1, 5),
    stringsAsFactors = FALSE
  )
}

# xgboost 3.x R boosters keep the evaluation log / early-stopping info
# in ATTRIBUTES, not `$` elements (fit$evaluation_log is NULL).
xgb_eval_log <- function(fit) attr(fit, "evaluation_log")

xgb_best_iteration <- function(fit, maximize = TRUE) {
  elog <- xgb_eval_log(fit)
  if (is.null(elog) || nrow(elog) == 0L) return(NA_integer_)
  metric_col <- grep("auc|nloglik", colnames(elog), value = TRUE)[1]
  idx <- if (maximize) which.max(elog[[metric_col]]) else which.min(elog[[metric_col]])
  as.integer(elog$iter[idx])
}

predict_xgb_best <- function(fit, dmat, best_iter) {
  if (is.na(best_iter)) {
    as.numeric(predict(fit, dmat))
  } else {
    # xgboost 3.2.1.1 R API (issue #7): the formal is `iterationrange`
    # (no underscore) taking a 1-based numeric c(first, last):
    # c(1, k) predicts with the first k trees (verified empirically;
    # start = 0 errors in the C++ layer). The previous code passed
    # `iteration_range = list(1L, best_iter)`, which is swallowed by
    # `...` and silently ignored -- tuning fold AUCs were therefore
    # computed at the full early-stopped booster's default trees, not
    # at best_iter trees. Final fits train exactly final_rounds trees
    # and predict without a range, so they were unaffected directly;
    # only tuning-score-based config selection used the wrong trees.
    as.numeric(predict(
      fit, dmat, iterationrange = c(1L, as.integer(best_iter))
    ))
  }
}

xgb_base_params <- function(objective, eval_metric, cfg_row) {
  list(
    objective = objective,
    eval_metric = eval_metric,
    eta = cfg_row$eta,
    max_depth = cfg_row$max_depth,
    lambda = cfg_row$lambda,
    subsample = 0.8,
    colsample_bytree = 1,
    min_child_weight = 1,
    seed = 42L
  )
}

fit_logistic_regression <- function(binary_data, test_data, params) {
  train_df <- cbind(make_features(binary_data), label = binary_data$label)
  fit <- stats::glm(label ~ ., data = train_df, family = stats::binomial())
  probs <- as.numeric(stats::predict(
    fit, newdata = make_features(test_data), type = "response"
  ))
  # Keep coefficients + predictions only: a stored glm object captures
  # its formula environment (here: the whole binary_by_scenario list),
  # which would replicate ~60 MB into every one of the 72 fits.
  list(
    model = "logistic_regression",
    scenario_id = binary_data$scenario_id[1],
    horizon = binary_data$horizon[1],
    variant = binary_data$variant[1],
    feature_cols = MODEL_FEATURES,
    coefficients = stats::coef(fit),
    predictions = data.frame(loan_id = test_data$loan_id, prob = probs)
  )
}

fit_xgboost_binary <- function(binary_data, test_data, params,
                               n_folds = 3L, max_nrounds = 400L) {
  X <- as.matrix(make_features(binary_data)[, MODEL_FEATURES])
  y <- binary_data$label
  folds <- make_group_folds(binary_data$origination_month, n_folds)
  grid <- xgb_tune_grid()
  tuning <- do.call(rbind, lapply(seq_len(nrow(grid)), function(i) {
    cfg <- grid[i, ]
    fold_auc <- numeric(n_folds); fold_best <- integer(n_folds)
    for (k in seq_len(n_folds)) {
      tr_idx <- folds != k; va_idx <- folds == k
      dtr <- xgboost::xgb.DMatrix(X[tr_idx, , drop = FALSE], label = y[tr_idx])
      dva <- xgboost::xgb.DMatrix(X[va_idx, , drop = FALSE], label = y[va_idx])
      fit <- xgboost::xgb.train(
        params = xgb_base_params("binary:logistic", "auc", cfg),
        data = dtr, nrounds = max_nrounds,
        evals = list(val = dva), early_stopping_rounds = 30L, verbose = 0
      )
      fold_best[k] <- xgb_best_iteration(fit, maximize = TRUE)
      fold_auc[k] <- auc_rank(
        y[va_idx], predict_xgb_best(fit, dva, fold_best[k])
      )
    }
    data.frame(
      eta = cfg$eta, max_depth = cfg$max_depth, lambda = cfg$lambda,
      mean_auc = mean(fold_auc), median_best_iteration = median(fold_best)
    )
  }))

  best_row <- which.max(tuning$mean_auc)
  best_cfg <- grid[best_row, ]
  final_rounds <- max(10L, round(tuning$median_best_iteration[best_row]))
  final_fit <- xgboost::xgb.train(
    params = xgb_base_params("binary:logistic", "auc", best_cfg),
    data = xgboost::xgb.DMatrix(X, label = y),
    nrounds = final_rounds, verbose = 0
  )
  probs <- as.numeric(predict(
    final_fit, xgboost::xgb.DMatrix(as.matrix(make_features(test_data)[, MODEL_FEATURES]))
  ))
  list(
    model = "xgboost_binary",
    scenario_id = binary_data$scenario_id[1],
    horizon = binary_data$horizon[1],
    variant = binary_data$variant[1],
    feature_cols = MODEL_FEATURES,
    fit = final_fit,
    best_params = best_cfg,
    final_rounds = final_rounds,
    tuning = tuning,
    predictions = data.frame(loan_id = test_data$loan_id, prob = probs)
  )
}

fit_coxph <- function(train_data, params) {
  df <- cbind(
    make_features(train_data),
    event_time = train_data$event_time,
    event_indicator = train_data$event_indicator
  )
  fit <- survival::coxph(
    survival::Surv(event_time, event_indicator) ~ .,
    data = df, x = TRUE, y = TRUE
  )
  list(
    model = "coxph",
    scenario_id = train_data$scenario_id[1],
    feature_cols = MODEL_FEATURES,
    fit = fit
  )
}

fit_xgboost_survival <- function(train_data, params,
                                 n_folds = 3L, max_nrounds = 400L) {
  X <- as.matrix(make_features(train_data)[, MODEL_FEATURES])
  # XGBoost survival encoding: positive time = event, negative = censored
  y_surv <- ifelse(train_data$event_indicator == 1L,
                   train_data$event_time, -train_data$event_time)
  folds <- make_group_folds(train_data$origination_month, n_folds)
  grid <- xgb_tune_grid()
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
  best_cfg <- grid[best_row, ]
  final_rounds <- max(10L, round(tuning$median_best_iteration[best_row]))
  final_fit <- xgboost::xgb.train(
    params = xgb_base_params("survival:cox", "cox-nloglik", best_cfg),
    data = xgboost::xgb.DMatrix(X, label = y_surv),
    nrounds = final_rounds, verbose = 0
  )
  list(
    model = "xgboost_survival",
    scenario_id = train_data$scenario_id[1],
    feature_cols = MODEL_FEATURES,
    fit = final_fit,
    best_params = best_cfg,
    final_rounds = final_rounds,
    tuning = tuning
  )
}

# --- Per-scenario family fits ----------------------------------------------
# Branches zip training_train with training_test (both pattern targets,
# aligned by scenario branch). binary_by_scenario is passed whole as a
# regular named-list argument and this scenario's 8 datasets are
# selected by scenario_id inside the branch -- map() over nested list
# targets flattens them, so selection by name is the robust route.

fit_binary_family_branch <- function(train_data, test_data, binary_by_scenario,
                                     params, family = c("logistic", "xgboost")) {
  family <- match.arg(family)
  scenario_id <- train_data$scenario_id[1]
  if (!identical(test_data$scenario_id[1], scenario_id)) {
    stop("branch misalignment: train scenario ", scenario_id,
         " vs test scenario ", test_data$scenario_id[1], call. = FALSE)
  }
  binary_sets <- binary_by_scenario[[scenario_id]]
  if (is.null(binary_sets) ||
      length(binary_sets) != length(params$horizons) * 2L ||
      !all(vapply(binary_sets, function(x) x$scenario_id[1], character(1)) == scenario_id)) {
    stop("binary datasets for scenario ", scenario_id,
         " missing or misaligned in binary_by_scenario", call. = FALSE)
  }
  fit_one <- if (family == "logistic") {
    function(ds) fit_logistic_regression(ds, test_data, params)
  } else {
    function(ds) fit_xgboost_binary(ds, test_data, params)
  }
  out <- lapply(binary_sets, fit_one)
  names(out) <- vapply(out, function(x) sprintf("h%d_%s", x$horizon, x$variant), character(1))
  out
}

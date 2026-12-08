# Phase A Steps 7-8 (not yet implemented): the 4-model comparison grid
#   LR (binary)            | CoxPH (survival)
#   XGB binary:logistic    | XGB survival:cox
# The two XGBoost variants are tuned independently (grouped CV by
# origination month/cohort). Survival models are fit once on the
# Month-48-censored training view and converted to
# P(default by h | x) = 1 - S(h|x) via the Breslow baseline hazard.

fit_logistic_regression <- function(train_data, params, horizon, variant) {
  stop("Phase A Step 7 not yet implemented: fit_logistic_regression()", call. = FALSE)
}

fit_xgboost_binary <- function(train_data, params, horizon, variant) {
  stop("Phase A Step 7 not yet implemented: fit_xgboost_binary()", call. = FALSE)
}

fit_coxph <- function(train_data, params) {
  stop("Phase A Step 7 not yet implemented: fit_coxph()", call. = FALSE)
}

fit_xgboost_survival <- function(train_data, params) {
  stop("Phase A Step 7 not yet implemented: fit_xgboost_survival()", call. = FALSE)
}

predict_default_by_horizon <- function(fit, new_data, horizons) {
  stop("Phase A Step 8 not yet implemented: predict_default_by_horizon()", call. = FALSE)
}

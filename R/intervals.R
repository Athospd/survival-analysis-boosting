# Paired confidence intervals for metric differences.
#
# AUC differences: DeLong's method (structural components V10/V01 per
# model, covariance across models sharing the same test loans).
# Brier differences: paired SE from per-loan squared-error differences
# (normal interval; test sets here are thousands+). KS is a non-smooth
# max statistic and is reported as a point estimate only.
# Intervals are for prespecified contrasts (see builders in
# R/real_pipeline.R and R/metrics.R), per horizon -- not every cell.

delong_components <- function(y, score) {
  pos <- y == 1L
  n1 <- as.numeric(sum(pos)); n0 <- as.numeric(sum(!pos))
  if (n1 == 0 || n0 == 0) stop("DeLong needs both classes present", call. = FALSE)
  ord <- order(score)
  s_sorted <- score[ord]
  y_sorted <- pos[ord]
  group_id <- cumsum(!duplicated(s_sorted))
  pos_in_group <- tapply(y_sorted, group_id, sum)
  neg_in_group <- tapply(!y_sorted, group_id, sum)
  pos_before <- cumsum(pos_in_group) - pos_in_group
  neg_before <- cumsum(neg_in_group) - neg_in_group
  # Expand per-group counts to per-observation, then components.
  neg_before_obs <- neg_before[group_id]
  neg_in_obs <- neg_in_group[group_id]
  pos_before_obs <- pos_before[group_id]
  pos_in_obs <- pos_in_group[group_id]
  v10_sorted <- rep(NA_real_, length(y))
  v01_sorted <- rep(NA_real_, length(y))
  v10_sorted[y_sorted] <- (neg_before_obs[y_sorted] +
                             0.5 * neg_in_obs[y_sorted]) / n0
  # V01 for a negative at score s: P(pos score > s) + 0.5 P(pos score == s)
  v01_sorted[!y_sorted] <- (n1 - pos_before_obs[!y_sorted] -
                              0.5 * pos_in_obs[!y_sorted]) / n1
  v10 <- numeric(length(y)); v01 <- numeric(length(y))
  v10[ord] <- v10_sorted
  v01[ord] <- v01_sorted
  list(v10_pos = v10[pos], v01_neg = v01[!pos], auc = mean(v10[pos]))
}

paired_interval_numeric <- function(y, prob_a, prob_b, level = 0.95) {
  if (length(prob_a) != length(y) || length(prob_b) != length(y)) {
    stop("paired interval inputs must align by loan", call. = FALSE)
  }
  if (anyNA(prob_a) || anyNA(prob_b) || anyNA(y)) {
    stop("paired interval inputs contain NA", call. = FALSE)
  }
  z <- qnorm(1 - (1 - level) / 2)
  ca <- delong_components(y, prob_a)
  cb <- delong_components(y, prob_b)
  n1 <- as.numeric(sum(y == 1L)); n0 <- as.numeric(sum(y == 0L))
  var_a <- stats::var(ca$v10_pos) / n1 + stats::var(ca$v01_neg) / n0
  var_b <- stats::var(cb$v10_pos) / n1 + stats::var(cb$v01_neg) / n0
  cov_ab <- stats::cov(ca$v10_pos, cb$v10_pos) / n1 +
    stats::cov(ca$v01_neg, cb$v01_neg) / n0
  auc_diff <- ca$auc - cb$auc
  auc_se <- sqrt(max(var_a + var_b - 2 * cov_ab, 0))

  d_brier <- (prob_a - y)^2 - (prob_b - y)^2
  brier_diff <- mean(d_brier)
  brier_se <- stats::sd(d_brier) / sqrt(length(y))

  data.frame(
    auc_a = ca$auc, auc_b = cb$auc, auc_diff = auc_diff,
    auc_se = auc_se,
    auc_lo = auc_diff - z * auc_se, auc_hi = auc_diff + z * auc_se,
    brier_a = mean((prob_a - y)^2), brier_b = mean((prob_b - y)^2),
    brier_diff = brier_diff, brier_se = brier_se,
    brier_lo = brier_diff - z * brier_se, brier_hi = brier_diff + z * brier_se
  )
}

# Factorial summary for simulation intervals (issue #6.1, replacing
# the old scenario-cluster t): the 9 design cells (censoring x
# nonlinearity) are a factorial design, not exchangeable replicates,
# so pooling 9 scenario means into one t interval conflated design
# heterogeneity with sampling uncertainty. Instead, per contrast x
# horizon x nonlinearity level, the estimate is the equal-weight
# marginal mean over censoring cells, with SE from the pooled
# within-cell variance across Monte Carlo replicates (the replicate
# is the sampling unit; df = N - n_cells). Also reports an exact
# sign test over replicate units (wins) and Holm-adjusted p-values
# within each horizon x metric family (11 contrasts x 3 levels);
# loan-level intervals in intervals_table itself remain
# exploratory/unadjusted.
factorial_summary <- function(intervals, scenario_grid) {
  if (!"scenario_id" %in% colnames(intervals)) {
    stop("factorial_summary() needs a scenario_id column", call. = FALSE)
  }
  key <- match(intervals$scenario_id, scenario_grid$scenario_id)
  if (anyNA(key)) {
    stop("intervals contain scenarios absent from scenario_grid", call. = FALSE)
  }
  intervals$censoring_rate <- scenario_grid$censoring_rate[key]
  intervals$nonlinearity_level <- scenario_grid$nonlinearity_level[key]
  levels_nl <- unique(scenario_grid$nonlinearity_level)

  marginal <- function(s, col) {
    cells <- split(s[[col]], s$censoring_rate)
    cell_means <- vapply(cells, mean, numeric(1))
    reps <- vapply(cells, length, integer(1))
    resid <- unlist(lapply(cells, function(x) x - mean(x)), use.names = FALSE)
    df <- length(resid) - length(cells)
    est <- mean(cell_means)
    if (df < 1L) {
      return(list(mean = est, se = NA_real_, lo = NA_real_, hi = NA_real_,
                  p = NA_real_, df = df))
    }
    s2 <- sum(resid^2) / df
    se <- sqrt(s2 * sum(1 / reps) / length(cells)^2)
    crit <- qt(0.975, df = df)
    list(
      mean = est, se = se,
      lo = est - crit * se, hi = est + crit * se,
      p = 2 * stats::pt(-abs(est / se), df = df), df = df
    )
  }

  combos <- unique(intervals[, c("contrast", "horizon", "nonlinearity_level")])
  rows <- lapply(seq_len(nrow(combos)), function(i) {
    s <- intervals[
      intervals$contrast == combos$contrast[i] &
        intervals$horizon == combos$horizon[i] &
        intervals$nonlinearity_level == combos$nonlinearity_level[i], ]
    a <- marginal(s, "auc_diff")
    b <- marginal(s, "brier_diff")
    wins <- sum(s$auc_diff > 0); losses <- sum(s$auc_diff < 0)
    sign_p <- if (wins + losses > 0L) {
      stats::binom.test(wins, wins + losses, 0.5)$p.value
    } else NA_real_
    data.frame(
      contrast = combos$contrast[i],
      horizon = combos$horizon[i],
      nonlinearity_level = combos$nonlinearity_level[i],
      n_cells = length(unique(s$censoring_rate)),
      n_units = nrow(s),
      auc_mean = a$mean, auc_se = a$se, auc_lo = a$lo, auc_hi = a$hi,
      auc_p = a$p,
      auc_wins = wins, auc_sign_p = sign_p,
      brier_mean = b$mean, brier_se = b$se, brier_lo = b$lo,
      brier_hi = b$hi, brier_p = b$p,
      stringsAsFactors = FALSE
    )
  })
  out <- do.call(rbind, rows)
  out$auc_p_holm <- ave(
    out$auc_p, out$horizon,
    FUN = function(p) stats::p.adjust(p, method = "holm")
  )
  out$brier_p_holm <- ave(
    out$brier_p, out$horizon,
    FUN = function(p) stats::p.adjust(p, method = "holm")
  )
  out$nonlinearity_level <- factor(out$nonlinearity_level, levels = levels_nl)
  out <- out[order(out$contrast, out$horizon, out$nonlinearity_level), ]
  out$nonlinearity_level <- as.character(out$nonlinearity_level)
  rownames(out) <- NULL
  out
}

# Achieved minimum detectable effects (issue #6.2): from the pooled
# within-cell replicate SD of each contrast, the marginal-mean SE
# and MDE at 80% power (two-sided alpha 0.05) for the replicated
# design. Retrospective power for the single-seed v2 design is not
# computable (no replicates); this is the design's achieved MDE.
power_mde_table <- function(intervals, scenario_grid) {
  fs <- factorial_summary(intervals, scenario_grid)
  crit <- stats::qt(0.975, df = fs$n_units - fs$n_cells) +
    stats::qt(0.80, df = fs$n_units - fs$n_cells)
  # rep_sd: recover from se = sd * sqrt(mean(1/R_c))/C, balanced here
  # (equal reps per cell in make_scenario_grid): sd = se * sqrt(n_units).
  data.frame(
    contrast = fs$contrast,
    horizon = fs$horizon,
    nonlinearity_level = fs$nonlinearity_level,
    n_units = fs$n_units,
    rep_sd_auc = fs$auc_se * sqrt(fs$n_units),
    se_auc = fs$auc_se,
    mde80_auc = crit * fs$auc_se,
    stringsAsFactors = FALSE
  )
}

# Prespecified contrasts: (model_a, variant_a) - (model_b, variant_b).
interval_contrasts <- function() {
  data.frame(
    contrast = c(
      "XGB binary (code0) - CoxPH",
      "CoxPH - LR (code0)",
      "XGB survival - XGB binary (code0)",
      "XGB survival - CoxPH",
      "XGB binary (code0) - LR (code0)",
      "CoxPH crude - CoxPH net",
      "XGB survival crude - XGB survival net",
      "LR code0 - LR exclude",
      "XGB binary code0 - XGB binary exclude",
      "CoxPH crude - XGB binary (code0)",
      "XGB survival crude - XGB binary (code0)"
    ),
    model_a = c("xgboost_binary", "coxph", "xgboost_survival",
                "xgboost_survival", "xgboost_binary",
                "coxph_crude", "xgboost_survival_crude",
                "logistic_regression", "xgboost_binary",
                "coxph_crude", "xgboost_survival_crude"),
    variant_a = c("code0", "n/a", "n/a", "n/a", "code0",
                  "n/a", "n/a", "code0", "code0", "n/a", "n/a"),
    model_b = c("coxph", "logistic_regression", "xgboost_binary",
                "coxph", "logistic_regression",
                "coxph", "xgboost_survival",
                "logistic_regression", "xgboost_binary",
                "xgboost_binary", "xgboost_binary"),
    variant_b = c("n/a", "code0", "code0", "n/a", "code0",
                  "n/a", "n/a", "exclude", "exclude", "code0", "code0"),
    stringsAsFactors = FALSE
  )
}

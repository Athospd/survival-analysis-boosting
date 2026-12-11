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
  # Paired Wilcoxon signed-rank test on per-loan squared errors
  # (issue #27): distribution-robust companion to the paired SE.
  brier_wilcox_p <- tryCatch(
    stats::wilcox.test(d_brier, mu = 0, exact = FALSE)$p.value,
    error = function(e) NA_real_
  )

  data.frame(
    auc_a = ca$auc, auc_b = cb$auc, auc_diff = auc_diff,
    auc_se = auc_se,
    auc_lo = auc_diff - z * auc_se, auc_hi = auc_diff + z * auc_se,
    brier_a = mean((prob_a - y)^2), brier_b = mean((prob_b - y)^2),
    brier_diff = brier_diff, brier_se = brier_se,
    brier_lo = brier_diff - z * brier_se, brier_hi = brier_diff + z * brier_se,
    brier_wilcox_p = brier_wilcox_p
  )
}

# Paired loan-bootstrap for KS differences (issue #27): KS is a
# non-smooth max statistic with no analytic paired SE, so bootstrap
# is the standard route (cf. Dirick, Claeskens & Baesens 2017).
# Resamples loans once per group and reuses the same resamples for
# every model combo, so contrast diffs are paired.
ks_bootstrap <- function(y, prob_mat, B = 1000L, seed = 1L) {
  n <- length(y)
  J <- ncol(prob_mat)
  ords <- vector("list", J); pos_list <- vector("list", J)
  ge_list <- vector("list", J); point <- numeric(J)
  for (j in seq_len(J)) {
    sc <- prob_mat[, j]
    ord <- order(-sc)
    ys <- y[ord]; ss <- sc[ord]
    ords[[j]] <- ord
    pos_list[[j]] <- ys == 1L
    ge_list[[j]] <- which(c(ss[-length(ss)] != ss[-1], TRUE))
    point[j] <- ks_statistic(y, sc)
  }
  set.seed(as.integer(seed))
  boot <- matrix(NA_real_, nrow = B, ncol = J,
                 dimnames = list(NULL, colnames(prob_mat)))
  for (b in seq_len(B)) {
    w <- tabulate(sample.int(n, n, replace = TRUE), n)
    for (j in seq_len(J)) {
      ws <- w[ords[[j]]]
      pos <- pos_list[[j]]
      cw <- cumsum(ws * pos)
      ct <- cumsum(ws)
      tp <- cw[n]; fp <- ct[n] - tp
      if (tp > 0 && fp > 0) {
        ge <- ge_list[[j]]
        boot[b, j] <- max(cw[ge] / tp - (ct[ge] - cw[ge]) / fp)
      }
    }
  }
  list(point = point, boot = boot)
}

# Scenario-level (cluster) summary for simulation intervals: average
# each contrast's diff within scenario (over horizons), then a t
# interval over scenario means. This treats the scenario -- not the
# loan -- as the replication unit for DGP-level claims.
scenario_cluster_summary <- function(intervals) {
  if (!"scenario_id" %in% colnames(intervals)) {
    stop("scenario_cluster_summary() needs a scenario_id column", call. = FALSE)
  }
  agg <- aggregate(
    cbind(auc_diff, brier_diff) ~ scenario_id + contrast,
    data = intervals, mean
  )
  do.call(rbind, lapply(split(agg, agg$contrast), function(s) {
    t_ci <- function(x) {
      n <- length(x)
      if (n < 2L) return(c(mean = mean(x), lo = NA_real_, hi = NA_real_))
      m <- mean(x); se <- sd(x) / sqrt(n)
      crit <- qt(0.975, df = n - 1L)
      c(mean = m, lo = m - crit * se, hi = m + crit * se)
    }
    a <- t_ci(s$auc_diff); b <- t_ci(s$brier_diff)
    data.frame(
      contrast = s$contrast[1], n_scenarios = nrow(s),
      auc_mean = a[["mean"]], auc_lo = a[["lo"]], auc_hi = a[["hi"]],
      brier_mean = b[["mean"]], brier_lo = b[["lo"]], brier_hi = b[["hi"]],
      stringsAsFactors = FALSE
    )
  }))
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

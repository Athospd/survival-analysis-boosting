# Presentation summaries for the simulated data (Phase A Step 2 output).
# Used by report/report_eda.qmd; pure functions over simulated_all.

# Grace-adjusted follow-up by origination month (issue #14): the
# single source for the follow-up tables in report_eda.qmd and
# report_training_evaluation.qmd, mirroring the adapter's
# grace-adjusted floored follow-up (R/adapt.R). Shown at the
# grace = 45d example; across grace options (15-60d) values differ
# by at most 1 month.
followup_table <- function(params, months = c(1, 12, 24, 36, 37, 48),
                           grace_days = 45) {
  data.frame(
    origination_month = months,
    cohort = ifelse(months %in% params$train_months, "train", "test"),
    training_followup_g45 = pmax(
      0L, floor(params$train_cutoff - months - grace_days / 30)
    ),
    evaluation_followup_g45 = pmax(
      0L, floor(params$obs_end_date - months - grace_days / 30)
    )
  )
}

scenario_outcome_table <- function(sim, grid) {
  rows <- lapply(seq_len(nrow(grid)), function(i) {
    s <- sim[sim$scenario_id == grid$scenario_id[i], ]
    data.frame(
      scenario_id = grid$scenario_id[i],
      censoring_rate = grid$censoring_rate[i],
      nonlinearity_level = grid$nonlinearity_level[i],
      n = nrow(s),
      prepaid_share = mean(s$outcome_status_latent == "prepaid"),
      default_share = mean(s$outcome_status_latent == "default"),
      matured_share = mean(s$outcome_status_latent == "matured"),
      interaction_prevalence = mean(s$interaction_flag),
      stringsAsFactors = FALSE
    )
  })
  do.call(rbind, rows)
}

# DGP v3: prepayment_rate is per-loan (scenario base rate x covariate
# multiplier), so summarise its within-scenario distribution rather
# than reporting a single loan's draw as the scenario rate.
calibration_table <- function(sim, grid) {
  rows <- lapply(seq_len(nrow(grid)), function(i) {
    s <- sim[sim$scenario_id == grid$scenario_id[i], ]
    data.frame(
      scenario_id = grid$scenario_id[i],
      target_prepaid = grid$censoring_rate[i],
      realized_prepaid = mean(s$outcome_status_latent == "prepaid"),
      mean_prepayment_rate = mean(s$prepayment_rate),
      min_prepayment_rate = min(s$prepayment_rate),
      max_prepayment_rate = max(s$prepayment_rate),
      stringsAsFactors = FALSE
    )
  })
  do.call(rbind, rows)
}

interaction_table <- function(sim, params) {
  levels_sorted <- params$nonlinearity_levels
  rows <- list()
  k <- 0L
  for (lev in levels_sorted) {
    for (flag in c(FALSE, TRUE)) {
      s <- sim[sim$nonlinearity_level == lev & sim$interaction_flag == flag, ]
      k <- k + 1L
      rows[[k]] <- data.frame(
        nonlinearity_level = lev,
        interaction_flag = flag,
        n = nrow(s),
        default_share = mean(s$outcome_status_latent == "default"),
        default_by_36 = mean(
          s$outcome_status_latent == "default" & s$outcome_time_latent <= 36
        ),
        stringsAsFactors = FALSE
      )
    }
  }
  out <- do.call(rbind, rows)
  rownames(out) <- NULL
  out
}

default_by_horizon_table <- function(sim, grid, horizons) {
  rows <- lapply(seq_len(nrow(grid)), function(i) {
    s <- sim[sim$scenario_id == grid$scenario_id[i], ]
    row <- data.frame(
      scenario_id = grid$scenario_id[i],
      nonlinearity_level = grid$nonlinearity_level[i],
      stringsAsFactors = FALSE
    )
    for (h in horizons) {
      row[[paste0("h", h)]] <- mean(
        s$outcome_status_latent == "default" & s$outcome_time_latent <= h
      )
    }
    row
  })
  out <- do.call(rbind, rows)
  rownames(out) <- NULL
  out
}

# Marginal net survival check: empirical P(event_time_raw_cont > h)
# vs the oracle average mean_x S(h|x) under the true Weibull DGP.
net_survival_check <- function(sim, params, horizons = seq(6, 48, by = 6)) {
  rows <- list()
  k <- 0L
  for (lev in params$nonlinearity_levels) {
    s <- sim[sim$nonlinearity_level == lev, ]
    for (h in horizons) {
      k <- k + 1L
      rows[[k]] <- data.frame(
        nonlinearity_level = lev,
        horizon = h,
        empirical = mean(s$event_time_raw_cont > h),
        oracle = mean(exp(-(h / params$weibull_scale)^params$weibull_shape *
                             exp(s$linear_predictor))),
        stringsAsFactors = FALSE
      )
    }
  }
  out <- do.call(rbind, rows)
  rownames(out) <- NULL
  out
}

risk_skew_table <- function(sim) {
  tertile <- cut(
    sim$latent_risk,
    breaks = quantile(sim$latent_risk, probs = c(0, 1/3, 2/3, 1)),
    include.lowest = TRUE,
    labels = c("low", "mid", "high")
  )
  share_table <- function(values, variable) {
    tab <- prop.table(table(tertile, values), margin = 1)
    data.frame(
      variable = variable,
      tertile = rownames(tab),
      option = colnames(tab),
      share = as.numeric(tab),
      row.names = NULL,
      stringsAsFactors = FALSE
    )
  }
  out <- rbind(
    share_table(sim$installments, "installments"),
    share_table(sim$grace_days, "grace_days")
  )
  out <- out[order(
    out$variable,
    match(out$tertile, c("low", "mid", "high")),
    as.numeric(out$option)
  ), ]
  rownames(out) <- NULL
  out
}

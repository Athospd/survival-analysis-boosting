# Crude-incidence oracle (issue #4): Aalen-Johansen CIF of default
# under the TRUE cause-specific hazards of the simulation DGP:
#   default hazard: Weibull(shape, scale) x exp(linear_predictor)
#   prepay hazard:  exponential(prepayment_rate) per loan
#                   (covariate-dependent in DGP v3)
#   maturity:       contract end at `installments` (no risk after)
#   CIF_d(h|x) = sum_{t<=min(h, installments)} S_d(t-) S_p(t-)
#                  * P(default at t | alive at t-, x)
# with the exact discrete-time hazard split used in R/competing_risks.R.
# This is the achievable ceiling for the crude-incidence ground truth
# the metrics score against (prepaid-before-h coded 0). The existing
# adapter oracle_S_h columns are NET-risk survival (reference only).

compute_crude_oracle <- function(simulated, params) {
  horizons <- params$horizons
  max_h <- max(horizons)
  out <- do.call(rbind, lapply(sort(unique(simulated$scenario_id)), function(scen) {
    s <- simulated[simulated$scenario_id == scen, ]
    # Per-loan prepayment rates since DGP v3 (covariate-dependent);
    # constant within scenario before that.
    lambda_p <- s$prepayment_rate
    k <- s$weibull_shape[1]; scale <- s$weibull_scale[1]
    risk_d <- exp(s$linear_predictor)
    cif <- numeric(nrow(s))
    cif_at <- list()
    prev_Hd <- numeric(nrow(s))
    for (t in seq_len(max_h)) {
      Hd_t <- ((t / scale)^k) * risk_d
      dH_d <- Hd_t - prev_Hd
      active <- t <= s$installments
      haz_d <- dH_d * active
      haz_p <- lambda_p * active
      haz_total <- haz_d + haz_p
      surv_before <- exp(-prev_Hd) * exp(-lambda_p * (t - 1))
      prob_event <- 1 - exp(-haz_total)
      share_d <- ifelse(haz_total > 0, haz_d / haz_total, 0)
      cif <- cif + surv_before * prob_event * share_d
      if (t %in% horizons) cif_at[[as.character(t)]] <- cif
      prev_Hd <- Hd_t
    }
    res <- data.frame(
      scenario_id = scen,
      loan_id = s$loan_id,
      installments = s$installments,
      stringsAsFactors = FALSE
    )
    for (h in horizons) {
      res[[paste0("oracle_CIF_", h)]] <- cif_at[[as.character(h)]]
    }
    res
  }))
  rownames(out) <- NULL

  cif_cols <- paste0("oracle_CIF_", horizons)
  cif_mat <- as.matrix(out[, cif_cols])
  if (any(!is.finite(cif_mat)) || any(cif_mat < 0 | cif_mat > 1) ||
      any(diff(t(cif_mat)) < -1e-12)) {
    stop("oracle crude CIF outside [0,1] or non-monotone in horizon", call. = FALSE)
  }
  out
}

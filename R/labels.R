# Phase A Step 6: per-horizon binary label datasets.
#
# Built from the TRAINING view's TRAIN split only (censored at
# train_cutoff = 48; origination months 1-36). For horizon h:
#   label 1  -- observed default with event_time <= h
#   label 0  -- known no-default by h: default/prepaid/matured AFTER h,
#               or observed maturity (event_time == installments)
#               at any time (matured is always 0, both variants)
#   ambiguous-- prepaid or calendar-censored with event_time <= h
#               (left observation before h without an outcome):
#               variant "exclude" drops these rows, variant "code0"
#               labels them 0 (the documented bias of each branch)
# Censored with event_time > h is NOT ambiguous: follow-up past h with
# no default proves label 0.
#
# Output retains the adapted columns (incl. oracle_S_* for reference;
# Step 7 model fitting must use its explicit feature allowlist, never
# the oracle columns) plus horizon, variant, and label.

make_binary_labels <- function(data, params, horizon, variant = c("exclude", "code0")) {
  variant <- match.arg(variant)
  if (length(horizon) != 1L || !(horizon %in% params$horizons)) {
    stop("horizon must be one of params$horizons", call. = FALSE)
  }
  if (!all(data$observation_end == params$train_cutoff) ||
      !all(data$origination_month %in% params$train_months) ||
      length(unique(data$scenario_id)) != 1L) {
    stop("make_binary_labels() expects one scenario of the training view's train split",
         call. = FALSE)
  }

  is_default_by_h <- data$event_status == "default" & data$event_time <= horizon
  is_ambiguous <- data$event_time <= horizon &
    data$event_status %in% c("prepaid", "censored")

  keep <- if (variant == "exclude") !is_ambiguous else rep(TRUE, nrow(data))
  out <- data[keep, ]
  out$label <- as.integer(is_default_by_h[keep])
  out$horizon <- horizon
  out$variant <- variant
  rownames(out) <- NULL

  validate_binary_labels(out, data, params, horizon, variant)
  out
}

validate_binary_labels <- function(out, source, params, horizon, variant) {
  where <- sprintf("binary labels h=%d variant=%s scenario=%s",
                   horizon, variant, source$scenario_id[1])
  fail <- function(fmt, ...) stop(sprintf(fmt, ...), call. = FALSE)

  if (!all(out$horizon == horizon) || !all(out$variant == variant)) {
    fail("%s: horizon/variant columns inconsistent with branch", where)
  }
  expected_label <- as.integer(out$event_status == "default" & out$event_time <= horizon)
  if (!all(out$label == expected_label)) {
    fail("%s: label != 1{observed default by horizon}", where)
  }
  ambiguous_kept <- out$event_time <= horizon &
    out$event_status %in% c("prepaid", "censored")
  if (variant == "exclude" && any(ambiguous_kept)) {
    fail("%s: exclude variant kept ambiguous prepaid/censored-before-h rows", where)
  }
  if (variant == "code0" && nrow(out) != nrow(source)) {
    fail("%s: code0 variant must keep every source row", where)
  }
  if (any(out$label[out$event_status == "matured"] != 0L)) {
    fail("%s: matured loans must always be coded 0", where)
  }
  if (!all(out$loan_id %in% source$loan_id)) {
    fail("%s: loan_ids not a subset of the source train split", where)
  }
  invisible(out)
}

combine_binary_datasets <- function(branch_list, scenario_grid, params) {
  expected <- expand.grid(
    scenario_id = scenario_grid$scenario_id,
    horizon = params$horizons,
    variant = c("exclude", "code0"),
    stringsAsFactors = FALSE
  )
  keys <- vapply(branch_list, function(x) {
    sprintf("%s|%d|%s", x$scenario_id[1], x$horizon[1], x$variant[1])
  }, character(1))
  expected_keys <- sprintf("%s|%d|%s", expected$scenario_id, expected$horizon, expected$variant)
  if (length(branch_list) != nrow(expected) || !setequal(keys, expected_keys)) {
    stop("expected ", nrow(expected), " binary branches (9 scenarios x ",
         length(params$horizons), " horizons x 2 variants), got ",
         length(branch_list), " with mismatched keys", call. = FALSE)
  }
  branch_list <- branch_list[match(expected_keys, keys)]
  for (branch in branch_list) {
    if (any(branch$event_time > branch$followup_months)) {
      stop("post-cap leakage in binary branch ", branch$scenario_id[1],
           " h=", branch$horizon[1], " variant=", branch$variant[1], call. = FALSE)
    }
  }
  combined <- do.call(rbind, branch_list)
  rownames(combined) <- NULL
  combined
}

# Group the 72 branches by scenario (scenario_grid order): a named
# list of 9 lists, each holding that scenario's 8 binary datasets.
# Used to align binary datasets with per-scenario branches downstream.
combine_binary_by_scenario <- function(branch_list, scenario_grid, params) {
  horizon_variant <- expand.grid(
    horizon = params$horizons,
    variant = c("exclude", "code0"),
    stringsAsFactors = FALSE
  )
  keys <- vapply(branch_list, function(x) {
    sprintf("%s|%d|%s", x$scenario_id[1], x$horizon[1], x$variant[1])
  }, character(1))
  expected_keys <- sprintf(
    "%s|%d|%s",
    rep(scenario_grid$scenario_id, each = nrow(horizon_variant)),
    rep(horizon_variant$horizon, times = nrow(scenario_grid)),
    rep(horizon_variant$variant, times = nrow(scenario_grid))
  )
  if (length(branch_list) != length(expected_keys) || !setequal(keys, expected_keys)) {
    stop("binary branch keys do not match the 9 x horizons x variants grid",
         call. = FALSE)
  }
  branch_list <- branch_list[match(expected_keys, keys)]
  per_scenario <- split(
    branch_list,
    rep(seq_len(nrow(scenario_grid)), each = nrow(horizon_variant))
  )
  combo_names <- sprintf("h%d_%s", horizon_variant$horizon, horizon_variant$variant)
  per_scenario <- lapply(per_scenario, function(x) {
    names(x) <- combo_names
    x
  })
  names(per_scenario) <- scenario_grid$scenario_id
  per_scenario
}

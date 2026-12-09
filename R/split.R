# Phase A Step 5: out-of-time split by origination cohort.
# train = origination months 1-36, test = origination months 37-48.
#
# The split is a function of origination_month ONLY, derived from the
# adapted view generically, so applying it to the training view and
# the evaluation view partitions the identical loan_ids into train
# and test in both views (validate_split_consistency enforces this
# when both views are in hand). No loan is ever trained on in one
# view and graded in the other.

split_origination <- function(data, params, view = c("training", "evaluation")) {
  view <- match.arg(view)
  validate_adapted(data, params, view)

  is_train <- data$origination_month %in% params$train_months
  is_test <- data$origination_month %in% params$test_months
  if (any(is_train & is_test) || !all(is_train | is_test)) {
    stop("origination_month values do not partition into train/test months",
         call. = FALSE)
  }

  train <- data[is_train, ]
  test <- data[is_test, ]
  rownames(train) <- NULL
  rownames(test) <- NULL

  validate_split(train, test, params, view)
  list(train = train, test = test)
}

validate_split <- function(train, test, params, view = c("training", "evaluation")) {
  view <- match.arg(view)
  where <- sprintf("split %s view, scenario %s", view, train$scenario_id[1])
  fail <- function(fmt, ...) stop(sprintf(fmt, ...), call. = FALSE)

  if (nrow(train) == 0L || nrow(test) == 0L) {
    fail("%s: train and test must both be non-empty", where)
  }
  if (!setequal(unique(train$origination_month), params$train_months) ||
      !setequal(unique(test$origination_month), params$test_months)) {
    fail("%s: cohort months do not match train_months/test_months", where)
  }
  if (length(intersect(train$loan_id, test$loan_id)) > 0) {
    fail("%s: loan_id overlap between train and test", where)
  }
  if (length(unique(c(train$scenario_id, test$scenario_id))) != 1L) {
    fail("%s: split mixes scenarios", where)
  }
  if (nrow(train) + nrow(test) != params$n_loans_per_scenario) {
    fail("%s: train + test rows (%d) != loans per scenario (%d)", where,
         nrow(train) + nrow(test), params$n_loans_per_scenario)
  }
  invisible(list(train = train, test = test))
}

# Cross-view invariant: the same loan_ids must be train (and test) in
# the Month-48 view as in the Month-84 view.
validate_split_consistency <- function(training_split, evaluation_split) {
  for (part in c("train", "test")) {
    a <- sort(training_split[[part]]$loan_id)
    b <- sort(evaluation_split[[part]]$loan_id)
    if (!identical(a, b)) {
      stop("split inconsistency: ", part, " loan_ids differ between views",
           call. = FALSE)
    }
  }
  invisible(TRUE)
}

extract_split <- function(split_list, part = c("train", "test")) {
  part <- match.arg(part)
  if (!all(c("train", "test") %in% names(split_list))) {
    stop("extract_split() expects a list with train and test elements", call. = FALSE)
  }
  split_list[[part]]
}

combine_split_parts <- function(branch_list, scenario_grid, params,
                                part = c("train", "test"),
                                view = c("training", "evaluation")) {
  part <- match.arg(part)
  view <- match.arg(view)
  if (length(branch_list) != nrow(scenario_grid)) {
    stop("expected ", nrow(scenario_grid), " scenario branches, got ",
         length(branch_list), call. = FALSE)
  }
  ids <- vapply(branch_list, function(x) x$scenario_id[1], character(1))
  if (!setequal(ids, scenario_grid$scenario_id)) {
    stop("branch scenario_ids do not match scenario_grid", call. = FALSE)
  }
  branch_list <- branch_list[match(scenario_grid$scenario_id, ids)]

  expected_months <- if (part == "train") params$train_months else params$test_months
  calendar_end <- if (view == "training") params$train_cutoff else params$obs_end_date
  for (branch in branch_list) {
    if (length(unique(branch$scenario_id)) != 1L ||
        !all(branch$origination_month %in% expected_months) ||
        !all(branch$observation_end == calendar_end) ||
        any(branch$event_time > branch$followup_months)) {
      stop("invalid ", view, " ", part, " branch for scenario ",
           branch$scenario_id[1], call. = FALSE)
    }
  }
  combined <- do.call(rbind, branch_list)
  rownames(combined) <- NULL
  combined
}

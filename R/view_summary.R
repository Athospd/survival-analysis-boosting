# Presentation summaries comparing the training/evaluation views
# (Phase A Step 3 output). Used by report/report_training_evaluation.qmd.

cohort_of <- function(df, params) {
  ifelse(df$origination_month %in% params$train_months, "train", "test")
}

status_by_cohort_table <- function(df, params, view_label) {
  cohort <- cohort_of(df, params)
  rows <- list()
  k <- 0L
  for (co in c("train", "test")) {
    s <- df[cohort == co, ]
    for (st in c("default", "prepaid", "matured", "censored")) {
      k <- k + 1L
      rows[[k]] <- data.frame(
        view = view_label,
        cohort = co,
        n = nrow(s),
        event_status = st,
        share = mean(s$event_status == st),
        stringsAsFactors = FALSE
      )
    }
  }
  out <- do.call(rbind, rows)
  rownames(out) <- NULL
  out
}

default_share_by_month <- function(df, params, view_label) {
  months <- sort(unique(df$origination_month))
  data.frame(
    view = view_label,
    origination_month = months,
    cohort = ifelse(months %in% params$train_months, "train", "test"),
    n = vapply(months, function(m) sum(df$origination_month == m), integer(1)),
    default_share = vapply(months, function(m) {
      mean(df$event_indicator[df$origination_month == m] == 1L)
    }, numeric(1)),
    censored_share = vapply(months, function(m) {
      mean(df$event_status[df$origination_month == m] == "censored")
    }, numeric(1)),
    stringsAsFactors = FALSE
  )
}

cross_view_mismatches <- function(training, evaluation) {
  # Align evaluation rows to training rows by scenario + loan.
  idx <- match(
    paste(training$scenario_id, training$loan_id),
    paste(evaluation$scenario_id, evaluation$loan_id)
  )
  if (anyNA(idx)) stop("cross-view alignment failed: loan missing in evaluation view")
  ev <- evaluation[idx, ]
  seen <- training$event_status != "censored"
  sum(ev$event_time[seen] != training$event_time[seen] |
        ev$event_status[seen] != training$event_status[seen])
}

censored_resolution_table <- function(training, evaluation) {
  idx <- match(
    paste(training$scenario_id, training$loan_id),
    paste(evaluation$scenario_id, evaluation$loan_id)
  )
  ev <- evaluation[idx, ]
  was_censored <- training$event_status == "censored"
  resolved <- ev$event_status[was_censored]
  data.frame(
    event_status_evaluation = c("default", "prepaid", "matured", "censored"),
    n = vapply(c("default", "prepaid", "matured", "censored"),
               function(st) sum(resolved == st), integer(1)),
    stringsAsFactors = FALSE
  )
}

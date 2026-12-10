# Phase B Step 12: real-data (Lending Club) adapter.
#
# Raw accepted-loans file -> latent outcomes -> fixed-schema views,
# mirroring the simulated adapter's two-date design on real calendar
# months (month index = months since Jan-2007, so Jan-2007 = 1):
#   obs_end (snapshot)   Apr-2019 (idx 148; max last_credit_pull_d)
#   train_cutoff         Mar-2016 (idx 111)
#   train cohorts        issue <= Dec-2014 (idx <= 96)
#   test cohorts         Jan-2015..Mar-2016 (idx 97..111)
# Loans issued after Mar-2016 are excluded at ingest: they cannot be
# graded at the 36-month horizon by the Apr-2019 snapshot (PLAN.md
# Stage-2 rule: shrink the graded horizon or the test cohort, never
# grade against censored labels). Test cohorts get 36-50 months of
# evaluation follow-up, covering all horizons {6,12,24,36}.
#
# Event-time convention (monthly granularity, %b-%Y dates):
#   event_time = months from first due (issue month + 1) to the
#   outcome month, i.e. diff_months(issue, outcome) - 1, floored at 1
#   and capped at term. Follow-up in a view is likewise
#   calendar_end_idx - issue_idx - 1, floored at 0.
#   Charged Off / Default (+ policy-code variants): event month =
#   chargeoff approximation last_pymnt + 4 months (120-day rule; the
#   file has no charge-off date column), or issue + 5 if never paid.
#   Fully Paid: outcome month = last_pymnt; "matured" if the payoff
#   reached the scheduled term, else "prepaid" (most Fully Paid loans
#   pay off early: median 14/41 months before term for 36/60m loans).
#   Current / Late / In Grace Period: latent right-censoring at the
#   snapshot.
#
# Schema mirrors the simulated adapted views (amount_limit = loan_amnt,
# amount_lend = funded_amnt, utilization_ratio = revol_util/100,
# grace_days = 15 constant LC convention, first_due = 15th of the month
# after issue) plus real-only origination features (grade, FICO
# midpoint, income, DTI, purpose, employment length, interest rate).

month_index <- function(dates) {
  (as.integer(format(dates, "%Y")) - 2007L) * 12L +
    as.integer(format(dates, "%m"))
}

parse_month_year <- function(x) {
  as.Date(paste("01", x), format = "%d %b-%Y")
}

get_real_params <- function() {
  idx <- function(y, m) (y - 2007L) * 12L + m
  list(
    obs_end_idx = idx(2019L, 4L),
    train_cutoff_idx = idx(2016L, 3L),
    train_cohort_max_idx = idx(2014L, 12L),
    test_cohort_min_idx = idx(2015L, 1L),
    test_cohort_max_idx = idx(2016L, 3L),
    grace_days = 15L,
    max_horizon = 36L,
    # Step-13 compute budget: deterministic subsample of the training
    # cohorts for model fitting/tuning (test split always scored in full)
    train_sample_n = 200000L,
    sample_seed = 20261210L
  )
}

validate_real_params <- function(params) {
  fail <- function(fmt, ...) stop(sprintf(fmt, ...), call. = FALSE)
  if (!(params$train_cutoff_idx < params$obs_end_idx)) {
    fail("train_cutoff_idx must be < obs_end_idx")
  }
  if (!(params$train_cohort_max_idx < params$test_cohort_min_idx &&
        params$test_cohort_min_idx <= params$test_cohort_max_idx)) {
    fail("train/test cohort month ranges are inconsistent")
  }
  grading_followup <- params$obs_end_idx - params$test_cohort_max_idx - 1L
  if (grading_followup < params$max_horizon) {
    fail("last test vintage has only %d grading months (< max horizon %d)",
         grading_followup, params$max_horizon)
  }
  if (!isTRUE(params$train_sample_n > 0)) {
    fail("train_sample_n must be positive")
  }
  invisible(params)
}

parse_emp_length <- function(x) {
  out <- rep(NA_real_, length(x))
  out[x == "< 1 year"] <- 0.5
  out[x == "1 year"] <- 1
  out[x == "2 years"] <- 2
  out[x == "3 years"] <- 3
  out[x == "4 years"] <- 4
  out[x == "5 years"] <- 5
  out[x == "6 years"] <- 6
  out[x == "7 years"] <- 7
  out[x == "8 years"] <- 8
  out[x == "9 years"] <- 9
  out[x == "10+ years"] <- 10
  out
}

adapt_real_latent <- function(path, params) {
  if (!file.exists(path)) {
    stop("Lending Club file not found at ", path, " — download ",
         "accepted_2007_to_2018Q4.csv per docs/phase_b_data_source.md",
         call. = FALSE)
  }
  raw <- data.table::fread(
    path,
    select = c(
      "id", "loan_amnt", "funded_amnt", "term", "int_rate", "grade",
      "sub_grade", "emp_length", "annual_inc", "issue_d", "loan_status",
      "purpose", "dti", "fico_range_low", "fico_range_high", "revol_util",
      "last_pymnt_d", "last_credit_pull_d"
    ),
    colClasses = list(character = c("id", "term", "grade", "sub_grade"))
  )

  # Drop footer junk rows (non-numeric id, e.g. "Total amount funded…")
  # and loans issued after the last gradeable test cohort.
  issue_date <- parse_month_year(raw$issue_d)
  issue_idx <- month_index(issue_date)
  term_m <- suppressWarnings(
    as.integer(trimws(sub("\\s*months$", "", raw$term)))
  )
  keep <- grepl("^[0-9]+$", raw$id) &
    !is.na(issue_idx) & !is.na(term_m) &
    issue_idx <= params$test_cohort_max_idx
  raw <- raw[keep, ]
  issue_date <- issue_date[keep]
  issue_idx <- issue_idx[keep]
  term_m <- term_m[keep]

  last_pymnt_idx <- month_index(parse_month_year(raw$last_pymnt_d))
  status <- trimws(raw$loan_status)
  is_default <- status %in% c(
    "Charged Off", "Default",
    "Does not meet the credit policy. Status:Charged Off"
  )
  is_paid <- status %in% c(
    "Fully Paid", "Does not meet the credit policy. Status:Fully Paid"
  )

  event_idx <- rep(NA_integer_, nrow(raw))
  event_idx[is_default] <- ifelse(
    is.na(last_pymnt_idx[is_default]),
    issue_idx[is_default] + 5L,
    last_pymnt_idx[is_default] + 4L
  )
  event_idx[is_paid] <- last_pymnt_idx[is_paid]

  latent_status <- ifelse(
    is_default, "default",
    ifelse(is_paid, "paid", "censored_snapshot")
  )
  latent_time <- ifelse(
    latent_status == "censored_snapshot",
    params$obs_end_idx - issue_idx - 1L,
    pmax(1L, event_idx - issue_idx - 1L)
  )
  is_matured <- is_paid & !is.na(event_idx) &
    (event_idx - issue_idx - 1L) >= term_m
  latent_status[is_matured] <- "matured"
  latent_status[is_paid & !is_matured & !is.na(event_idx)] <- "prepaid"
  latent_time[latent_status == "matured"] <- term_m[latent_status == "matured"]
  latent_time[latent_status == "default"] <-
    pmin(latent_time[latent_status == "default"],
         term_m[latent_status == "default"])

  revol_util_pct <- suppressWarnings(as.numeric(sub("%$", "", raw$revol_util)))
  grade_num <- match(raw$grade, LETTERS[1:7])
  sub_grade_num <- suppressWarnings(
    as.integer(sub("^[A-G]", "", raw$sub_grade))
  )

  latent <- data.frame(
    loan_id = raw$id,
    origination_date = issue_date,
    origination_month = issue_idx,
    installments = term_m,
    latent_time = latent_time,
    latent_status = latent_status,
    loan_amnt = raw$loan_amnt,
    funded_amnt = raw$funded_amnt,
    int_rate = raw$int_rate,
    grade = raw$grade,
    grade_num = grade_num,
    sub_grade_num = sub_grade_num,
    emp_length_years = parse_emp_length(raw$emp_length),
    annual_inc = raw$annual_inc,
    dti = raw$dti,
    fico_mid = (raw$fico_range_low + raw$fico_range_high) / 2,
    purpose = raw$purpose,
    revol_util_pct = revol_util_pct,
    stringsAsFactors = FALSE
  )

  validate_real_latent(latent, params)
  latent
}

validate_real_latent <- function(latent, params) {
  fail <- function(fmt, ...) stop(sprintf(fmt, ...), call. = FALSE)
  if (nrow(latent) == 0L) fail("real latent cohort is empty")
  if (anyDuplicated(latent$loan_id)) fail("duplicated loan_id in real latent data")
  if (!all(latent$installments %in% c(36L, 60L))) {
    fail("installments outside {36, 60}")
  }
  if (any(latent$origination_month > params$test_cohort_max_idx)) {
    fail("loans issued after the last gradeable test cohort were kept")
  }
  if (!all(latent$latent_status %in% c("default", "prepaid", "matured", "censored_snapshot"))) {
    fail("unexpected latent_status values")
  }
  active <- latent$latent_status != "censored_snapshot"
  if (any(latent$latent_time[active] < 1L)) {
    fail("non-censored latent outcomes must have latent_time >= 1")
  }
  invisible(latent)
}

derive_real_view <- function(latent, params, view = c("training", "evaluation")) {
  view <- match.arg(view)
  calendar_end <- if (view == "training") {
    params$train_cutoff_idx
  } else {
    params$obs_end_idx
  }
  followup <- pmax(0L, calendar_end - latent$origination_month - 1L)

  observed <- latent$latent_status != "censored_snapshot" &
    latent$latent_time <= followup
  event_status <- ifelse(observed, latent$latent_status, "censored")
  event_time <- pmin(latent$latent_time, followup)

  # First due date: 15th of the month after issue (LC convention).
  od_year <- as.integer(format(latent$origination_date, "%Y"))
  od_month <- as.integer(format(latent$origination_date, "%m"))
  due_month <- od_month + 1L
  due_year <- od_year + (due_month > 12L)
  due_month <- ((due_month - 1L) %% 12L) + 1L
  first_due_date <- as.Date(sprintf("%04d-%02d-15", due_year, due_month))

  out <- data.frame(
    loan_id = latent$loan_id,
    origination_date = latent$origination_date,
    first_due_date = first_due_date,
    origination_month = latent$origination_month,
    installments = latent$installments,
    event_time = event_time,
    event_status = event_status,
    event_indicator = as.integer(event_status == "default"),
    amount_limit = latent$loan_amnt,
    amount_lend = latent$funded_amnt,
    utilization_ratio = latent$revol_util_pct / 100,
    grace_days = params$grace_days,
    grade = latent$grade,
    grade_num = latent$grade_num,
    sub_grade_num = latent$sub_grade_num,
    fico_mid = latent$fico_mid,
    annual_inc = latent$annual_inc,
    dti = latent$dti,
    int_rate = latent$int_rate,
    purpose = latent$purpose,
    emp_length_years = latent$emp_length_years,
    observation_end = calendar_end,
    followup_months = followup,
    stringsAsFactors = FALSE
  )
  validate_real_view(out, params, view)
  out
}

validate_real_view <- function(out, params, view = c("training", "evaluation")) {
  view <- match.arg(view)
  calendar_end <- if (view == "training") {
    params$train_cutoff_idx
  } else {
    params$obs_end_idx
  }
  where <- sprintf("real %s view", view)
  fail <- function(fmt, ...) stop(sprintf(fmt, ...), call. = FALSE)
  if (!all(out$observation_end == calendar_end) ||
      !all(out$followup_months == pmax(0L, calendar_end - out$origination_month - 1L))) {
    fail("%s: followup_months inconsistent with calendar cap", where)
  }
  if (any(out$event_time > out$followup_months)) {
    fail("%s: event_time beyond follow-up (leakage)", where)
  }
  if (!all(out$event_status %in% c("default", "prepaid", "matured", "censored"))) {
    fail("%s: unexpected event_status values", where)
  }
  if (!all(out$event_indicator == as.integer(out$event_status == "default"))) {
    fail("%s: event_indicator mismatch", where)
  }
  censored <- out$event_status == "censored"
  if (!all(out$event_time[censored] == out$followup_months[censored])) {
    fail("%s: censored rows must sit at the follow-up cap", where)
  }
  if (!all(out$event_time[out$event_status == "matured"] ==
           out$installments[out$event_status == "matured"])) {
    fail("%s: matured rows must have event_time == installments", where)
  }
  if (anyNA(out$loan_id) || anyNA(out$origination_date) ||
      anyNA(out$installments) || anyNA(out$event_time)) {
    fail("%s: core columns contain NA", where)
  }
  invisible(out)
}

adapt_real <- function(path, params) {
  latent <- adapt_real_latent(path, params)
  list(
    training = derive_real_view(latent, params, "training"),
    evaluation = derive_real_view(latent, params, "evaluation")
  )
}

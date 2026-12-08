# Survival vs. Boosting vs. Classification for Personal Loan Credit Risk
# Phase A (simulation) pipeline skeleton -- Step 1 of PLAN.md build order.
#
# Only the configuration targets and the four report stubs are wired up so
# far. Steps 2-10 (simulation, adapter, split, labels, models, metrics)
# land as additional targets here as each step is implemented; their stub
# functions already live in R/ and stop with a clear "not yet implemented"
# message until then.
#
# Key design (see PLAN.md): two observation dates are kept separate.
#   train_cutoff = 48  -- what the model sees when trained/scored
#   obs_end_date = 84  -- Months 49-84, used only to grade test predictions

library(targets)
library(tarchetypes)

tar_source()

# Packages are loaded in (parallel) workers. Extend this list as later
# steps add dependencies (e.g. survival, xgboost, yardstick, ggplot2).
tar_option_set(
  packages = c("targets", "tarchetypes")
)

list(
  # --- Configuration -------------------------------------------------------
  # Single source of truth for every PLAN.md constant (calendar dates,
  # split, horizons, scenario grid). Validated on construction so a bad
  # edit fails fast instead of leaking post-cutoff information downstream.
  tar_target(
    plan_params,
    validate_plan_params(get_plan_params())
  ),

  # 9-scenario grid: 3 censoring/prepayment rates x 3 nonlinearity levels.
  # Steps 2+ branch over this grid (one branch per scenario).
  tar_target(
    scenario_grid,
    make_scenario_grid(plan_params)
  ),

  # --- Reports (stubs; populated in Steps 4 and 10) ------------------------
  # tar_quarto() auto-detects tar_read()/tar_load() calls inside each .qmd
  # and registers those targets as dependencies.
  tar_quarto(report_eda, "report/report_eda.qmd"),
  tar_quarto(report_methodology, "report/report_methodology.qmd"),
  tar_quarto(report_results, "report/report_results.qmd"),
  tar_quarto(report_conclusion, "report/report_conclusion.qmd")
)

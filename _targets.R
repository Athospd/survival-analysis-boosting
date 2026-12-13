# Survival vs. Boosting vs. Classification for Personal Loan Credit Risk
# Phase A (simulation) pipeline -- PLAN.md build order.
# Steps 1-3, 5-8 wired: configuration + simulation generator (branched over
# the 9-scenario grid) + adapter (Month-48 training view / Month-84
# evaluation view per scenario) + out-of-time split (identical loan_ids
# in both views) + per-horizon binary labels (training view, train split)
# + 4-model fits (independent XGBoost tuning, grouped CV by month)
# + Breslow conversion of survival fits to per-horizon probabilities
# + metrics on the shared Month-84 test population (oracle included)
# + reports. Step 10 (results/conclusion reports,
# labels, models, metrics, results) land as additional targets here as
# each step is implemented; their stub functions already live in R/ and
# stop with a clear "not yet implemented" message until then.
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
  packages = c("targets", "tarchetypes", "ggplot2", "xgboost", "survival"),
  controller = crew::crew_controller_local(workers = 4L)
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

  # --- Step 2: simulation generator ----------------------------------------
  # One branch per scenario (9 branches). Each branch retains latent,
  # calendar-uncensored event/prepay times; Step 3's adapter derives
  # the Month-48 training view and Month-84 evaluation view from them.
  tar_target(
    simulated_loans,
    simulate_loans(scenario_grid, plan_params),
    pattern = map(scenario_grid),
    iteration = "list"
  ),

  # Row-bound, re-validated union of all scenario branches.
  tar_target(
    simulated_all,
    combine_simulated(simulated_loans, scenario_grid, plan_params)
  ),

  # --- Step 3: dataset adapter ---------------------------------------------
  # Per scenario, derive the fixed-schema views from the latent times:
  # training (censored at train_cutoff = 48; models/tuning only) and
  # evaluation (observed to obs_end_date = 84; grading only).
  tar_target(
    adapted_training,
    adapt_view(simulated_loans, plan_params, view = "training"),
    pattern = map(simulated_loans),
    iteration = "list"
  ),
  tar_target(
    adapted_evaluation,
    adapt_view(simulated_loans, plan_params, view = "evaluation"),
    pattern = map(simulated_loans),
    iteration = "list"
  ),

  # Row-bound, re-validated unions of each view across scenarios.
  tar_target(
    adapted_training_all,
    combine_adapted_views(adapted_training, scenario_grid, plan_params, view = "training")
  ),
  tar_target(
    adapted_evaluation_all,
    combine_adapted_views(adapted_evaluation, scenario_grid, plan_params, view = "evaluation")
  ),

  # --- Step 5: out-of-time split -------------------------------------------
  # By origination_month only (train 1-36, test 37-48), applied to each
  # view separately; identical loan_ids land in train/test in both views.
  tar_target(
    split_training,
    split_origination(adapted_training, plan_params, view = "training"),
    pattern = map(adapted_training),
    iteration = "list"
  ),
  tar_target(
    split_evaluation,
    split_origination(adapted_evaluation, plan_params, view = "evaluation"),
    pattern = map(adapted_evaluation),
    iteration = "list"
  ),
  tar_target(
    training_train,
    extract_split(split_training, part = "train"),
    pattern = map(split_training),
    iteration = "list"
  ),
  tar_target(
    training_test,
    extract_split(split_training, part = "test"),
    pattern = map(split_training),
    iteration = "list"
  ),
  tar_target(
    evaluation_train,
    extract_split(split_evaluation, part = "train"),
    pattern = map(split_evaluation),
    iteration = "list"
  ),
  tar_target(
    evaluation_test,
    extract_split(split_evaluation, part = "test"),
    pattern = map(split_evaluation),
    iteration = "list"
  ),

  # Row-bound unions of each view x cohort across scenarios.
  tar_target(
    training_train_all,
    combine_split_parts(training_train, scenario_grid, plan_params, part = "train", view = "training")
  ),
  tar_target(
    training_test_all,
    combine_split_parts(training_test, scenario_grid, plan_params, part = "test", view = "training")
  ),
  tar_target(
    evaluation_train_all,
    combine_split_parts(evaluation_train, scenario_grid, plan_params, part = "train", view = "evaluation")
  ),
  tar_target(
    evaluation_test_all,
    combine_split_parts(evaluation_test, scenario_grid, plan_params, part = "test", view = "evaluation")
  ),

  # --- Step 6: per-horizon binary label datasets ---------------------------
  # From the training view's train split only: 9 scenarios x 4 horizons x
  # 2 variants (exclude / code0) = 72 branches. Matured always coded 0.
  tar_target(horizons_vec, plan_params$horizons),
  tar_target(label_variants, c("exclude", "code0")),
  tar_target(
    binary_datasets,
    make_binary_labels(training_train, plan_params,
                       horizon = horizons_vec, variant = label_variants),
    pattern = cross(training_train, horizons_vec, label_variants),
    iteration = "list"
  ),
  tar_target(
    binary_datasets_all,
    combine_binary_datasets(binary_datasets, scenario_grid, plan_params)
  ),

  # --- Step 7: fit the 4-model grid ----------------------------------------
  # Binary families zip training_train x training_test branches (aligned
  # by scenario) and select that scenario's 8 binary datasets by name
  # from binary_by_scenario (passed whole; map() over nested lists
  # flattens them, so selection happens inside the branch function).
  tar_target(
    binary_by_scenario,
    combine_binary_by_scenario(binary_datasets, scenario_grid, plan_params)
  ),
  # Binary families: 8 fits each (4 horizons x 2 variants), each with
  # test-split predictions. XGBoost tuned per dataset (grouped CV).
  tar_target(
    fits_logistic,
    fit_binary_family_branch(training_train, training_test, binary_by_scenario,
                             plan_params, family = "logistic"),
    pattern = map(training_train, training_test),
    iteration = "list"
  ),
  tar_target(
    fits_xgboost_binary,
    fit_binary_family_branch(training_train, training_test, binary_by_scenario,
                             plan_params, family = "xgboost"),
    pattern = map(training_train, training_test),
    iteration = "list"
  ),
  # Survival families: one fit per scenario on the full censored train
  # split. Probabilities come in Step 8 (Breslow conversion).
  tar_target(
    fits_coxph,
    fit_coxph(training_train, plan_params),
    pattern = map(training_train),
    iteration = "list"
  ),
  tar_target(
    fits_xgboost_survival,
    fit_xgboost_survival(training_train, plan_params),
    pattern = map(training_train),
    iteration = "list"
  ),

  # --- Step 8: Breslow conversion ------------------------------------------
  # Survival fits -> P(default by h | x) on the test split, per scenario.
  tar_target(
    predictions_coxph,
    predict_survival_probabilities(
      fits_coxph, training_train, training_test, plan_params
    ),
    pattern = map(fits_coxph, training_train, training_test),
    iteration = "list"
  ),
  tar_target(
    predictions_xgboost_survival,
    predict_survival_probabilities(
      fits_xgboost_survival, training_train, training_test, plan_params
    ),
    pattern = map(fits_xgboost_survival, training_train, training_test),
    iteration = "list"
  ),
  tar_target(
    survival_predictions_all,
    combine_survival_predictions(
      predictions_coxph, predictions_xgboost_survival, scenario_grid
    )
  ),

  # --- Step 8b: competing-risks crude CIF variants -------------------------
  # Cause-specific (default/prepay) fits combined via Aalen-Johansen.
  tar_target(
    fits_coxph_crude,
    fit_coxph_crude_scenario(training_train, plan_params),
    pattern = map(training_train),
    iteration = "list"
  ),
  tar_target(
    fits_xgboost_survival_crude,
    fit_xgboost_survival_crude_scenario(training_train, plan_params),
    pattern = map(training_train),
    iteration = "list"
  ),
  tar_target(
    predictions_coxph_crude,
    predict_sim_crude(
      fits_coxph_crude, training_train, training_test, plan_params
    ),
    pattern = map(fits_coxph_crude, training_train, training_test),
    iteration = "list"
  ),
  tar_target(
    predictions_xgboost_survival_crude,
    predict_sim_crude(
      fits_xgboost_survival_crude, training_train, training_test, plan_params
    ),
    pattern = map(fits_xgboost_survival_crude, training_train, training_test),
    iteration = "list"
  ),
  tar_target(
    survival_crude_predictions_all,
    combine_crude_predictions(
      predictions_coxph_crude, predictions_xgboost_survival_crude, scenario_grid
    )
  ),

  # --- Step 9: metrics on the shared test population -----------------------
  # All model predictions (binary fits, survival Breslow probabilities,
  # oracle) assembled long; scored by AUC/KS/Brier against Month-84
  # evaluation-view ground truth (default-by-h, no exclusion).
  # Crude-incidence oracle: Aalen-Johansen CIF under the true hazards
  # (the ceiling for the scored crude estimand; oracle_S_* in the
  # adapted views remains the net-risk reference).
  tar_target(
    oracle_crude,
    compute_crude_oracle(simulated_all, plan_params)
  ),
  tar_target(
    all_predictions,
    assemble_predictions(
      fits_logistic, fits_xgboost_binary, survival_predictions_all,
      evaluation_test_all, plan_params,
      survival_crude_predictions = survival_crude_predictions_all,
      oracle_crude = oracle_crude,
      binary_datasets_all = binary_datasets_all
    )
  ),
  tar_target(
    metrics_table,
    compute_metrics(all_predictions, evaluation_test_all, scenario_grid, plan_params)
  ),
  # Re-asserts every prediction key is in the evaluation test split
  # whenever predictions or the test split change (issue #1).
  tar_target(
    predictions_check,
    check_predictions_population(
      all_predictions, evaluation_test_all, plan_params
    )
  ),
  tar_target(
    intervals_table,
    compute_sim_intervals(all_predictions, evaluation_test_all, plan_params)
  ),
  # Achieved MDEs from replicate variation (issue #6.2); used by the
  # methodology report's power section.
  tar_target(
    mde_table,
    power_mde_table(intervals_table, scenario_grid)
  ),

  # --- Step 9b: parameter-recovery / mechanism diagnostics (issue #7) -----
  # Diagnostic refits on DGP-scaled covariates (training split only);
  # see R/recovery.R. Benchmark rows (null / flag_only) enter via
  # assemble_predictions above.
  tar_target(
    recovery_fits,
    fit_recovery_cox(training_train, plan_params),
    pattern = map(training_train),
    iteration = "list"
  ),
  tar_target(recovery_table, combine_recovery(recovery_fits, plan_params)),
  tar_target(
    baseline_recovery_table,
    combine_baseline_recovery(recovery_fits, plan_params)
  ),
  tar_target(
    prepay_recovery_table,
    fit_prepay_recovery(training_train, plan_params)
  ),
  tar_target(
    ties_coef_table,
    ties_diagnostic_tables(training_train, plan_params)$coef
  ),
  tar_target(
    ties_baseline_table,
    ties_diagnostic_tables(training_train, plan_params)$baseline
  ),
  tar_target(
    flag_mechanism_table,
    compute_flag_mechanism_table(all_predictions, evaluation_test_all, plan_params)
  ),

  # --- Reports (stubs; populated in Steps 4 and 10) ------------------------
  # tar_quarto() auto-detects tar_read()/tar_load() calls inside each .qmd
  # and registers those targets as dependencies.
  tar_quarto(report_training_evaluation, "report/report_training_evaluation.qmd"),
  tar_quarto(report_eda, "report/report_eda.qmd"),
  tar_quarto(report_methodology, "report/report_methodology.qmd"),
  tar_quarto(report_risk_directions, "report/report_risk_directions.qmd"),
  tar_quarto(report_results, "report/report_results.qmd"),
  tar_quarto(report_final, "report/report_final.qmd"),
  tar_quarto(report_conclusion, "report/report_conclusion.qmd")
)

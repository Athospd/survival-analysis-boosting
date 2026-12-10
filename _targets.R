# Survival vs. Boosting vs. Classification for Personal Loan Credit Risk
# Phase A (simulation) pipeline -- PLAN.md build order.
# Steps 1-3, 5-8 wired: configuration + simulation generator (branched over
# the 9-scenario grid) + adapter (Month-48 training view / Month-84
# evaluation view per scenario) + out-of-time split (identical loan_ids
# in both views) + per-horizon binary labels (training view, train split)
# + 4-model fits (independent XGBoost tuning, grouped CV by month)
# + Breslow conversion of survival fits to per-horizon probabilities
# + metrics on the shared Month-84 test population (oracle included)
# + reports. Phase B (this branch): real-data adapter targets
# (real_latent / real_training / real_evaluation from the Lending Club
# file; Step 13 reruns split..metrics for real data as separate targets),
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
  packages = c("targets", "tarchetypes", "ggplot2", "xgboost", "survival", "data.table")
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

  # --- Step 9: metrics on the shared test population -----------------------
  # All model predictions (binary fits, survival Breslow probabilities,
  # oracle) assembled long; scored by AUC/KS/Brier against Month-84
  # evaluation-view ground truth (default-by-h, no exclusion).
  tar_target(
    all_predictions,
    assemble_predictions(
      fits_logistic, fits_xgboost_binary, survival_predictions_all,
      evaluation_test_all, plan_params
    )
  ),
  tar_target(
    metrics_table,
    compute_metrics(all_predictions, evaluation_test_all, scenario_grid, plan_params)
  ),

  # --- Phase B Step 12: real-data adapter -----------------------------------
  # Lending Club accepted loans -> latent outcomes -> fixed-schema views
  # (training capped Mar-2016, evaluation observed to Apr-2019 snapshot;
  # test cohorts Jan-2015..Mar-2016 fully gradeable at h<=36).
  tar_file(
    lending_club_file,
    "data/raw_lending_club/accepted_2007_to_2018Q4.csv"
  ),
  tar_target(
    real_params,
    validate_real_params(get_real_params())
  ),
  tar_target(
    real_latent,
    adapt_real_latent(lending_club_file, real_params)
  ),
  tar_target(
    real_training,
    derive_real_view(real_latent, real_params, view = "training")
  ),
  tar_target(
    real_evaluation,
    derive_real_view(real_latent, real_params, view = "evaluation")
  ),

  # --- Phase B Step 13: split -> labels -> models -> Breslow -> metrics ----
  # Real-data rerun (steps 5-9 analogues) as separate real_* targets.
  # Training fits use a deterministic 200k subsample of the train
  # cohorts; the test split is always scored in full.
  tar_target(
    real_split,
    split_real_views(real_training, real_evaluation, real_params)
  ),
  tar_target(real_train_training,
             extract_real_split(real_split, view = "training", part = "train")),
  tar_target(real_test_training,
             extract_real_split(real_split, view = "training", part = "test")),
  tar_target(real_train_evaluation,
             extract_real_split(real_split, view = "evaluation", part = "train")),
  tar_target(real_test_evaluation,
             extract_real_split(real_split, view = "evaluation", part = "test")),
  tar_target(
    real_train_sample,
    sample_real_train(real_train_training, real_params)
  ),
  tar_target(
    real_fits_logistic,
    fit_real_logistic_all(
      real_train_sample, real_test_training, real_params, plan_params
    )
  ),
  tar_target(
    real_fits_xgboost_binary,
    fit_real_xgboost_binary_all(
      real_train_sample, real_test_training, real_params, plan_params
    )
  ),
  tar_target(
    real_fits_coxph,
    fit_real_coxph(real_train_sample, real_test_training, real_params)
  ),
  tar_target(
    real_fits_xgboost_survival,
    fit_real_xgboost_survival(real_train_sample, real_test_training, real_params)
  ),
  tar_target(
    real_predictions_coxph,
    predict_real_survival(
      real_fits_coxph, real_train_sample, real_test_training,
      real_params, plan_params
    )
  ),
  tar_target(
    real_predictions_xgboost_survival,
    predict_real_survival(
      real_fits_xgboost_survival, real_train_sample, real_test_training,
      real_params, plan_params
    )
  ),
  # Competing-risks (crude CIF) variants: cause-specific fits for
  # default and prepay combined via Aalen-Johansen (see R/competing_risks.R).
  tar_target(
    real_fits_coxph_crude,
    fit_real_coxph_crude(real_train_sample, real_test_training, real_params)
  ),
  tar_target(
    real_fits_xgboost_survival_crude,
    fit_real_xgboost_survival_crude(
      real_train_sample, real_test_training, real_params
    )
  ),
  tar_target(
    real_predictions_coxph_crude,
    predict_real_crude(
      real_fits_coxph_crude, real_train_sample, real_test_training,
      real_params, plan_params
    )
  ),
  tar_target(
    real_predictions_xgboost_survival_crude,
    predict_real_crude(
      real_fits_xgboost_survival_crude, real_train_sample, real_test_training,
      real_params, plan_params
    )
  ),
  tar_target(
    real_metrics_table,
    compute_real_metrics(
      real_fits_logistic, real_fits_xgboost_binary,
      real_predictions_coxph, real_predictions_xgboost_survival,
      real_test_evaluation, real_params, plan_params,
      coxph_crude_predictions = real_predictions_coxph_crude,
      xgboost_survival_crude_predictions = real_predictions_xgboost_survival_crude
    )
  ),
  tar_target(
    real_intervals_table,
    compute_real_intervals(
      real_fits_logistic, real_fits_xgboost_binary,
      real_predictions_coxph, real_predictions_xgboost_survival,
      real_predictions_coxph_crude, real_predictions_xgboost_survival_crude,
      real_test_evaluation, real_params, plan_params
    )
  ),

  # --- Reports (stubs; populated in Steps 4 and 10) ------------------------
  # tar_quarto() auto-detects tar_read()/tar_load() calls inside each .qmd
  # and registers those targets as dependencies.
  tar_quarto(report_real_results, "report/report_real_results.qmd"),
  tar_quarto(report_training_evaluation, "report/report_training_evaluation.qmd"),
  tar_quarto(report_eda, "report/report_eda.qmd"),
  tar_quarto(report_methodology, "report/report_methodology.qmd"),
  tar_quarto(report_results, "report/report_results.qmd"),
  tar_quarto(report_conclusion, "report/report_conclusion.qmd")
)

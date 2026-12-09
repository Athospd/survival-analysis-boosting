# Survival vs. Boosting vs. Classification for Personal Loan Credit Risk

R `{targets}` pipeline comparing Logistic Regression, XGBoost (binary),
Cox PH, and XGBoost (`survival:cox`) under binary vs. time-to-event
target framing. Design, hypothesis, and build order: see `PLAN.md`.

## Layout (Phase A Steps 1-3, 5)

```
_targets.R          pipeline definition (config + scenario grid + simulation,
                    adapter, and split branched over 9 scenarios + reports)
R/
  config.R          plan parameters (train_cutoff = 48, obs_end_date = 84,
                    split, horizons, scenario grid, DGP constants) + validation
  simulate.R        Step 2: simulation generator (latent event/prepay times
                    retained; prepayment rate calibrated per scenario)
  sim_summary.R     presentation summaries of simulated_all (for the EDA report)
  view_summary.R    presentation summaries comparing training/evaluation views
  adapt.R           Step 3: adapter -> fixed schema; Month-48 training view
                    and Month-84 evaluation view, oracle S(h|x) columns,
                    leakage validation (no post-cap outcomes, no DGP columns)
  split.R           Step 5: out-of-time split (train months 1-36, test 37-48;
                    identical loan_ids in both views)
  labels.R          Step 6 stub: per-horizon binary labels (exclude/code0)
  models.R          Steps 7-8 stubs: 4 models + Breslow conversion
  metrics.R         Step 9 stub: AUC/KS/Brier vs. Month-84 ground truth
report/
  report_training_evaluation.qmd  Month-48 training vs Month-84 evaluation views
  report_eda.qmd        simulated-data & parametrization report (Step 2 output)
  report_methodology.qmd
  report_results.qmd
  report_conclusion.qmd   (must address the hypothesis ordering)
PLAN.md             design + build order (Steps 1-13)
.claude/skills/
  targetsboard/     project skill: working next to the targetsboard board
                    (vendored verbatim from Athospd/targetsboard
                    inst/skills/targetsboard @ 06c4714; update by re-copying
                    SKILL.md + references/ from upstream, don't edit in place)
```

Stubs in `R/` stop with a clear "not yet implemented" error and are not
wired as targets yet. As each step lands, add its targets to
`_targets.R` (branching over `scenario_grid`) and extend the `packages`
option in `tar_option_set()`.

## Run

```r
targets::tar_make()        # config + simulate 9 scenarios + render 4 reports
targets::tar_outdated()    # what would rerun next time
targets::tar_manifest()    # inspect targets/commands before running
```

The two-date calendar is the core invariant: models only ever see the
training view censored at `train_cutoff = 48`; Months 49-84
(`obs_end_date = 84`) exist solely to grade test predictions.

## Next

Step 4 (EDA) was covered early by `report_eda.qmd` and
`report_training_evaluation.qmd`. Next: Phase A Step 6 — per-horizon
binary datasets from the training view's train split (4 horizons x
exclude/code-as-0, matured always coded 0).

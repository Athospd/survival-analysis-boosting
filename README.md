# Survival vs. Boosting vs. Classification for Personal Loan Credit Risk

R `{targets}` pipeline comparing Logistic Regression, XGBoost (binary),
Cox PH, and XGBoost (`survival:cox`) under binary vs. time-to-event
target framing. Design, hypothesis, and build order: see `PLAN.md`.

## Layout (Phase A Steps 1-2)

```
_targets.R          pipeline definition (config + scenario grid + simulation
                    branched over 9 scenarios + report stubs)
R/
  config.R          plan parameters (train_cutoff = 48, obs_end_date = 84,
                    split, horizons, scenario grid, DGP constants) + validation
  simulate.R        Step 2: simulation generator (latent event/prepay times
                    retained; prepayment rate calibrated per scenario)
  sim_summary.R     presentation summaries of simulated_all (for the EDA report)
  adapt.R           Step 3 stub: adapter -> training/evaluation views
  split.R           Step 5 stub: out-of-time split
  labels.R          Step 6 stub: per-horizon binary labels (exclude/code0)
  models.R          Steps 7-8 stubs: 4 models + Breslow conversion
  metrics.R         Step 9 stub: AUC/KS/Brier vs. Month-84 ground truth
report/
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

Phase A Step 3: dataset adapter (`R/adapt.R`) — simulated output to the
fixed schema, emitting the Month-48 training view and the Month-84
evaluation view (metrics-only) from the latent times in `simulated_all`.

# Survival vs. Boosting vs. Classification for Personal Loan Credit Risk

R `{targets}` pipeline comparing Logistic Regression, XGBoost (binary),
Cox PH, and XGBoost (`survival:cox`) under binary vs. time-to-event
target framing. Design, hypothesis, and build order: see `PLAN.md`.

**Branches:** `simulated` holds the Phase A simulation study, `lending-club`
the Phase B real-data Lending Club analysis (`main` is the planning snapshot).
Both were renamed on 2026-12-10 for dataset clarity.

## Layout (Phase A Steps 1-10 complete)

```
_targets.R          pipeline definition (config + simulation/adapter/split/
                    labels/models branched over scenarios + reports)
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
  labels.R          Step 6: per-horizon binary labels (exclude/code0;
                    matured always 0; prepaid/censored-before-h ambiguous)
  models.R          Step 7: LR + XGB-binary (per horizon x variant, tuned),
                    CoxPH + XGB survival:cox (per scenario, tuned);
                    grouped CV by origination month, independent XGB tuning
  breslow.R         Step 8: Breslow baseline -> P(default by h | x) for both
                    survival models (note: XGBoost R predict returns hazard
                    ratios for survival:cox; log-transform to margins)
  metrics.R         Step 9: assemble all predictions (incl. oracle) and
                    score AUC/KS/Brier on the shared Month-84 test population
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

**Phase A is complete** (Steps 1–10): simulation → adapter (Month-48
training / Month-84 evaluation views) → split → binary labels → 4-model
fits → Breslow conversion → metrics → results/conclusion reports
(`report_results.qmd`, `report_conclusion.qmd`). Headline finding: on
AUC the four models are within ~0.005 of each other and of the oracle;
neither framing nor algorithm dominates at these effect sizes, the
boosting edge appears only under strong nonlinearity, and the
exclude-label variant's selection bias is the one first-order effect
(on Brier).

**Phase B (branch `lending-club`)**: Step 11 source report in
`docs/phase_b_data_source.md`; Step 12 real-data adapter
(`R/adapt_real.R`: Lending Club → latent outcomes → Mar-2016 training /
Apr-2019 evaluation views, 1,021,327 loans issued ≤Mar-2016); Step 13
real rerun (`R/real_pipeline.R`: split → binary labels → 4 models on a
200k training subsample → Breslow → metrics; `report_real_results.qmd`).
Real-data headline: framing advantage is horizon-dependent — binary
leads at 6m, survival leads at 36m (+0.005–0.012 AUC) — algorithm
choice is negligible throughout, and exclude-trained binary models
collapse at long horizons. Note: on this branch the simulated
`fits_xgboost_binary` et al. show as outdated due to an `auc_rank`
integer-overflow fix in `R/models.R` (no numeric change at Phase A
group sizes; the simulated branch is unaffected).

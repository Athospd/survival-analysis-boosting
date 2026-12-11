# Survival vs. Boosting vs. Classification for Personal Loan Credit Risk

## Hypothesis
`LR < XGB(binary) ?⋛? CoxPH < XGB(survival:cox)`
Survival framing uses more information (time-to-event, censoring) than fixed-horizon binary labels; boosting extracts more signal from features than a linear model. The open question is which effect dominates: does traditional XGBoost beat CoxPH, or does target framing beat algorithm choice? Results must directly address this.

## Comparison grid
|                  | Binary classification | Time-to-event (survival) |
|------------------|------------------------|---------------------------|
| Linear/simple    | Logistic Regression    | Cox PH                     |
| Gradient boosting| XGBoost (binary:logistic) | XGBoost (survival:cox) |

## Data

### Stage 1 (current priority): Simulated data
Purpose: validate the pipeline and methodology against known ground truth before trusting real data, and unblock scaffolding immediately.

**Business parameters simulated per loan** (realistic, used for feature engineering AND to build the non-linearity interaction term):
- `amount_limit`: log-normal, driven by a latent risk/income factor.
- `utilization_ratio ~ Beta(a,b)` (correlated with latent risk); `amount_lend = amount_limit * utilization_ratio`.
- `installments ∈ {12, 24, 36, 48}`: higher latent risk skews toward longer terms. This is the loan's actual contractual term (replaces the earlier fixed-36-month assumption).
- `grace_days ∈ {15, 30, 45, 60}`: higher latent risk skews toward 45-60 days.

**Generative design (Cox-type)**:
- Baseline hazard (Weibull) x `exp(linear terms + interaction term)`. Non-linearity levels (none/moderate/strong) are realized via a continuous
  bilinear interaction `I(x) = z_util * z_grace` (standardized `utilization_ratio` x standardized `grace_days`), parametrized by a variance-ratio
  strength `c` (0 / 0.5 / 1.5) solved into a coefficient `gamma` per scenario population -- see `report/report_nonlinearity_knob.qmd` for the
  formulas and diagnostics. (Supersedes the earlier hard-threshold idea, which under-powered the signal to a narrow population slice.)
- Survival clock starts at `first_due_date = origination_date + grace_days` (avoids immortal-time bias in the grace period); `grace_days` is ALSO kept as a covariate/feature, since it independently correlates with latent risk.
- Draw event time from the hazard; independently draw a prepayment time per scenario's target rate.
- `event_time = min(event_time_raw, prepay_time, installments)` -- i.e. administrative censoring at contract maturity is `installments`, not a fixed 36. The adapter/schema distinguishes:
  - **contract maturity** (`event_time == installments`, loan completed its term without defaulting -- a true censoring-at-completion case), vs.
  - **early prepayment** (`event_time < installments` and not a default) -- censored early, vs.
  - **default** (the event itself).
- Calendar/observation design, two separate clocks:
  - **`obs_end_date` = month 84**: the simulation's true lifecycle horizon -- every loan's actual eventual outcome (default/prepay/maturity) is simulated out to month 84, regardless of when it originated. This is the "ground truth" used only for grading.
  - **`train_cutoff` = month 48**: the snapshot date at which training data is built AND at which all models are scored. Both train and test loans are right-censored as of month 48 -- i.e. everything after month 48 is hidden from the models at fit/predict time.
  - Originations spread across calendar months 1-48. This makes the latest test vintage (originated month 48) fully unseasoned at `train_cutoff` (0 months of observed follow-up) but, thanks to `obs_end_date` = 84, its true 36-month-ahead outcome (month 48+36=84) is known and can be used to grade predictions accurately -- separating what the model saw at scoring time from what actually happened next.
  - This deliberately creates unseasoned recent vintages (see OOT split below) -- the scenario where survival models' natural right-censoring should show its clearest advantage over binary exclude/code-as-0.
- `event_time` floored with `ceiling()` so it's always in `{1, ..., installments}` (no zeros, for clean XGBoost survival-label sign encoding).
- Evaluation horizons stay capped at {6, 12, 24, 36} even though some loans run to 48 installments.
- Cox PH is correctly-specified when non-linearity = 0; XGBoost's edge should only appear when non-linearity > 0 -- the controlled test of the hypothesis.

**Scale & grid**:
- 20,000 simulated loans/scenario, monthly granularity.
- Scenario grid: 3 censoring/early-prepayment rates (~10% / 30% / 60%) x 3 non-linearity levels (none / moderate / strong) = 9 scenarios.
- Each scenario evaluated across all 4 models x 2 label-construction variants (see below) x 4 horizons.
- **Oracle baseline**: true Weibull `S(h|x)` computed directly from the known data-generating parameters (not fitted) is included as a 5th reference column in Phase A metrics tables only -- a sanity ceiling, not applicable once real data (Stage 2) has unknown ground truth.

Simulation output target maps into the same fixed internal schema as real data:
`loan_id, origination_date, first_due_date, installments, event_time, event_status (default/prepaid/matured), <features incl. amount_limit, amount_lend, utilization_ratio, grace_days>`

Sequencing: simulation study is built and validated FIRST. Real Lending Club sourcing (sub-agent dataset search) is deferred until pipeline + methodology are validated on simulation.

### Stage 2 (deferred): Real data
- Source: Lending Club loan-level data, maintained Kaggle mirror (to be located/confirmed by sub-agent: size, fields `issue_d`, `term`, `loan_status`, `last_pymnt_d`, FICO/grade, income, DTI, purpose, emp_length, etc.)
- Dataset-adapter target maps raw data -> the same fixed internal schema above.
- Downstream targets (EDA, modeling, metrics, reports) depend only on this schema, never on raw columns -> swapping datasets later means rewriting only the adapter.
- Features: origination-time only (exclude payment history, recoveries, anything post-origination).

## Split
Out-of-time by `origination_date`, within the `train_cutoff` = 48 snapshot: **train** = originations in calendar months 1-36 (fully seasoned as of month 48, full 36-month follow-up observed), **test** = originations in calendar months 37-48 (deliberately unseasoned as of month 48, relative to the 36-month max horizon -- the OOT right-censoring trap case). Models never see anything past month 48 at fit/predict time. Grading of test predictions uses the true outcomes simulated out to `obs_end_date` = 84 (see Data section), not just the censored status as of month 48. This is intentional: it's the clearest place to show survival models' natural right-censoring handling unseasoned loans without bias, vs. binary exclude/code-as-0 distortion.

## Horizons
6, 12, 24, 36 months.
- Survival models: fit once on full censored data; convert to `P(default by h | x) = 1 - S(h|x)` via Breslow baseline hazard estimator, evaluated at the same horizons.

## Label construction for binary models (sensitivity branch)
Loans that prepay/are censored before horizon h are handled two ways, run as parallel branches, documented as a known bias:
1. **Exclude**: drop these loans from that horizon's binary dataset (standard, introduces selection bias).
2. **Code as 0**: label them non-default (dilutes true default rate).
Loans reaching **contract maturity** (`event_time == installments`, completed term without default) before horizon h are always coded 0 in both branches -- they are a true non-event, not an ambiguous censoring case.
Report whichever choice changes the conclusion.

## Metrics
At each horizon, for all 4 models (x 2 label-construction variants where applicable, x oracle reference): AUC-ROC, KS statistic, Brier score.
**Shared test population**: all models/branches are scored against one fixed test population per horizon (the survival models' natural test set -- no exclusion), including scoring the Exclude-trained model's predictions on the loans it would otherwise have dropped, so no branch gets an easier/different test set.
One comparison table/plot per horizon plus a summary across horizons.
(IPCW C-index considered and explicitly deferred/out of scope for now.)

## Algorithm notes
- XGBoost survival uses `survival:cox` objective only (not AFT) -- revisit AFT only if `survival:cox` shows clear tie-related instability from discrete monthly time.
- XGBoost binary and XGBoost-survival are tuned independently (separate hyperparameter search, grouped CV by origination month/cohort) -- survival gradients scale differently than log-loss gradients.

## Deliverable
R `{targets}` pipeline, `.qmd` report branches as separate targets:
- `report_nonlinearity_knob.qmd` (built) -- design note: formulas, variance-based parametrization of the none/moderate/strong non-linearity
  levels (continuous bilinear interaction `z_util * z_grace`, strength `c = SD(gamma*I(x)) / SD(beta'x_lin)`), hazard-ratio surfaces and KM
  diagnostics. Resolves the earlier flaw where non-linearity levels had no quantitative definition and used an under-powered hard threshold.
- `report_feature_risk_relationship.qmd` (built) -- design note: direction and functional form for how `amount_limit`, `utilization_ratio`
  (`amount_lend`), `installments` and `grace_days` relate to an unobserved latent risk factor `z` (pure generating device, never fed to models),
  with diagnostics confirming realized correlations match intent (`amount_limit` weakly negative via a risk-haircut, the other three positive).
  Resolves the earlier flaw where `amount_limit`'s direction was unspecified/likely backwards, and clarifies that the hazard's linear predictor
  conditions on observed features only, never on `z` directly (fixing a structural issue in the first draft of `report_nonlinearity_knob.qmd`).
- `report_eda.qmd`
- `report_methodology.qmd`
- `report_results.qmd`
- `report_conclusion.qmd` (must explicitly address the hypothesis ordering above)

## Build order

### Phase A -- Simulation (current)
0. (done) `report_nonlinearity_knob.qmd` and `report_feature_risk_relationship.qmd` targets -- formulas, parametrization and diagnostics for the
   non-linearity knob and the feature/risk relationships (see Deliverable section).
1. Scaffold `targets` pipeline skeleton (`_targets.R`, `R/` functions dir, `report/` qmd dir). (`_targets.R` started; only holds step 0 so far.)
2. Simulation generator target: business params (`amount_limit`, `utilization_ratio`/`amount_lend`, `installments`, `grace_days`) + Weibull baseline hazard x linear/business-interaction term + prepay draw + originations spread across calendar months 1-48 + true lifecycle simulated out to `obs_end_date` = 84 -- parameterized by censoring rate + non-linearity level, branched over the 9-scenario grid.
3. Dataset-adapter: simulation output -> fixed schema (incl. maturity vs. early-prepayment vs. default distinction, oracle `S(h|x)` column, both the `train_cutoff`-censored view used for fit/predict and the `obs_end_date` true-outcome view used only for grading).
4. EDA target/report (on simulated data).
5. Out-of-time split target: train = calendar months 1-36, test = calendar months 37-48 (unseasoned slice), both views right-censored at `train_cutoff` = 48 for fit/predict.
6. Per-horizon binary datasets (4 horizons x 2 label-construction variants) target, maturity always coded 0.
7. Fit 4 models per scenario: LR, XGBoost-binary, CoxPH, XGBoost-survival:cox (independent hyperparameter tuning for the two XGBoost variants), trained only on `train_cutoff`-censored data.
8. Breslow conversion for the two survival models -> per-horizon probabilities.
9. Metrics target: AUC/KS/Brier per model per horizon per scenario per label variant, all scored against the shared test population using true outcomes from `obs_end_date` = 84, oracle column included.
10. Results + conclusion reports -- validate pipeline recovers expected ground-truth ordering across the scenario grid, and specifically examine the unseasoned-vintage test slice (graded against true month-84 outcomes) as the clearest demonstration of target-framing advantage.

### Phase B -- Real data (deferred until Phase A validated)
11. Sub-agent: locate Kaggle mirror of Lending Club data, confirm required fields exist, report size/path.
12. Dataset-adapter target (raw Lending Club -> fixed schema).
13. Re-run steps 4-10 on real data.

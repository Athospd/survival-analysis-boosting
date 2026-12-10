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
- `bureau_score`: FICO-like score in [320, 850], mean decreasing in latent risk (higher risk = lower score) + noise.
- `int_rate`: lender-assigned interest rate (% p.a.), increasing in latent risk + noise (mirrors the real-data pricing feature).
- `credit_card_spend`: monthly card spending, log-normal increasing in latent risk + noise.

**Generative design (Cox-type)**:
- Baseline hazard (Weibull) x `exp(linear terms + interaction term)`. Linear terms are in the observed features (utilization, log amount limit, installments, grace days, bureau score, interest rate, log card spend), so Cox PH is correctly specified at nonlinearity = none up to the exogenous vintage-drift term below. Non-linearity levels (none/moderate/strong; log-hazard boosts 0 / 0.8 / 1.6, strengthened from the original 0 / 0.6 / 1.2) are realized via business-grounded interaction flags: `(utilization_ratio > 0.9 & grace_days >= 45) OR (bureau_score < 620 & utilization_ratio > 0.75) OR (0.4 <= utilization_ratio <= 0.7 & bureau_score < 680 & grace_days >= 45)` (~16% prevalence; the third, mid-risk flag **reorders** risk rather than only amplifying the top-ranked group), not a generic abstract term.
- **Vintage drift** (issue #3): log-hazard += `0.3 * ((origination_month - 24.5) / 24)` — later cohorts are riskier at equal covariates. Drift is exogenous (origination month is not a model feature), so it exercises the two-date/seasoning design and breaks strict correct-specification in a controlled way.
- Survival clock starts at `first_due_date = origination_date + grace_days` (avoids immortal-time bias in the grace period); `grace_days` is ALSO kept as a covariate/feature, since it independently correlates with latent risk.
- Draw event time from the hazard; draw a **covariate-dependent** prepayment time: per-loan exponential hazard = scenario base rate (calibrated so the marginal prepaid share hits the scenario target) × `exp(0.045*(int_rate-12) - 0.6*(utilization-0.5) + 0.0025*(bureau_score-680))` — high-rate/low-utilization/high-bureau borrowers prepay faster (refinance incentive + ability), so censoring is covariate-dependent (issue #3). Conditional on observed covariates the two hazards remain independent, so this alone structurally favours no method.
- `event_time = min(event_time_raw, prepay_time, installments)` -- i.e. administrative censoring at contract maturity is `installments`, not a fixed 36. The adapter/schema distinguishes:
  - **contract maturity** (`event_time == installments`, loan completed its term without defaulting -- a true censoring-at-completion case), vs.
  - **early prepayment** (`event_time < installments` and not a default) -- censored early, vs.
  - **default** (the event itself).
- Calendar/observation design (two dates, deliberately separated): originations spread across calendar months 1-48; final observation date `obs_end_date = 84`; training/scoring cutoff `train_cutoff = 48`. Think of Month 48 as the moment the model is trained and scores loans -- it only sees outcomes observable up to calendar Month 48. Months 49-84 are the future after that decision point, retained solely to grade test predictions accurately. This deliberately creates unseasoned recent vintages in the training view (see OOT split below) -- the scenario where survival models' natural right-censoring should show its clearest advantage over binary exclude/code-as-0 -- without also censoring the evaluation itself.
- Two derived views from the same latent simulated outcomes (`event_time_raw`, prepay time, maturity at `installments`), so no information crosses the cutoff:
  - **Training view (censored at 48)**: follow-up for a loan originated in month `m` is capped at `48 - m` months. Events/prepayments after Month 48 are invisible; the loan is right-censored at `48 - m`. Used for *all* fitting, binary label construction, and hyperparameter tuning/CV -- nothing trained or tuned may use post-48 information.
  - **Evaluation view (observed to 84)**: follow-up is capped at `84 - m` months instead. Used only, after predictions are frozen, to construct ground-truth outcomes/labels for scoring the test set. Every test loan (originated months 37-48, see Split) therefore has 36-47 months of follow-up in this view -- enough to grade horizons up to 36 accurately, instead of grading against the same Month-48-censored data the model saw.
- `event_time` floored with `ceiling()` so it's always in `{1, ..., installments}` (no zeros, for clean XGBoost survival-label sign encoding). Calendar censoring at 48 (training view) / 84 (evaluation view) is applied on top of contract-maturity/prepayment censoring, whichever binds first.
- Evaluation horizons stay capped at {6, 12, 24, 36} even though some loans run to 48 installments. The 36-month cap is what `obs_end_date = 84` guarantees for the last (Month-48) vintage: `84 - 48 = 36` months of grading follow-up.
- Cox PH is correctly-specified when non-linearity = 0; XGBoost's edge should only appear when non-linearity > 0 -- the controlled test of the hypothesis.

**Scale & grid**:
- 20,000 simulated loans/scenario, monthly granularity.
- Scenario grid: 3 censoring/early-prepayment rates (~10% / 30% / 60%) x 3 non-linearity levels (none / moderate / strong) = 9 scenarios.
- Each scenario evaluated across all 4 models x 2 label-construction variants (see below) x 4 horizons.
- **Oracle baseline**: true Weibull `S(h|x)` computed directly from the known data-generating parameters (not fitted) is included as a 5th reference column in Phase A metrics tables only -- a sanity ceiling, not applicable once real data (Stage 2) has unknown ground truth.

Simulation output target maps into the same fixed internal schema as real data:
`loan_id, origination_date, first_due_date, installments, event_time, event_status (default/prepaid/matured), <features incl. amount_limit, amount_lend, utilization_ratio, grace_days, bureau_score, int_rate, credit_card_spend>`

Sequencing: simulation study is built and validated FIRST. Real Lending Club sourcing (sub-agent dataset search) is deferred until pipeline + methodology are validated on simulation.

### Stage 2 (deferred): Real data
- Source: Lending Club loan-level data, maintained Kaggle mirror (to be located/confirmed by sub-agent: size, fields `issue_d`, `term`, `loan_status`, `last_pymnt_d`, FICO/grade, income, DTI, purpose, emp_length, etc.)
- Dataset-adapter target maps raw data -> the same fixed internal schema above.
- Downstream targets (EDA, modeling, metrics, reports) depend only on this schema, never on raw columns -> swapping datasets later means rewriting only the adapter.
- Features: origination-time only (exclude payment history, recoveries, anything post-origination).
- Same two-date logic, if the available history allows it: pick a historical `train_cutoff` (model trained/scored as of that date, outcomes censored there) strictly before the data's actual `obs_end_date`, and reserve post-cutoff outcomes for grading only. If the real snapshot cannot give the last test vintage 36 months of post-cutoff follow-up, reduce the max graded horizon accordingly rather than grading against censored labels.

## Split
Out-of-time by `origination_date`, using the 48-month origination span: **train** = originations in calendar months 1-36, **test** = originations in calendar months 37-48. The split is by origination cohort only; the two observation dates above are applied orthogonally:

- **What the model sees (as of `train_cutoff = 48`)**: train loans have 12-47 months of follow-up (Month-36 originations only 12) and test loans 0-11 months -- deliberately unseasoned relative to the 36-month max horizon. This is the OOT right-censoring trap case and the clearest place to show survival models handling censoring naturally, vs. binary exclude/code-as-0 distortion. (Train loans are *not* fully seasoned in this view; claiming otherwise would leak post-48 outcomes into training.)
- **How predictions are graded (as of `obs_end_date = 84`)**: test loans have 36-47 months of follow-up (Months 49-84 outcomes), so follow-up covers every graded horizon {6, 12, 24, 36} for grading (prepay-before-horizon ambiguity remains, handled as specified below). Post-48 information never feeds fitting, tuning, or the binary label-construction branches -- it only scores their frozen predictions.

## Horizons
6, 12, 24, 36 months.
- Survival models: fit once on the full Month-48-censored training view (not the Month-84 evaluation view); convert to `P(default by h | x) = 1 - S(h|x)` via Breslow baseline hazard estimator, evaluated at the same horizons.

## Label construction for binary models (sensitivity branch)
Binary *training* labels are constructed in the training view only (censored at `train_cutoff = 48`): a loan defaulting after Month 48 is not yet a known default at training time. Test-set ground truth for scoring is constructed separately in the evaluation view (`obs_end_date = 84`). Loans that prepay/are censored before horizon h (in whichever view is being labelled) are handled two ways, run as parallel branches, documented as a known bias:
1. **Exclude**: drop these loans from that horizon's binary dataset (standard, introduces selection bias).
2. **Code as 0**: label them non-default (dilutes true default rate).
Loans reaching **contract maturity** (`event_time == installments`, completed term without default) before horizon h are always coded 0 in both branches -- they are a true non-event, not an ambiguous censoring case.
Report whichever choice changes the conclusion.

## Metrics
At each horizon, for all 4 models (x 2 label-construction variants where applicable, x oracle reference): AUC-ROC, KS statistic, Brier score.
**Shared test population**: all models/branches are scored against one fixed test population per horizon (the survival models' natural test set -- no exclusion), including scoring the Exclude-trained model's predictions on the loans it would otherwise have dropped, so no branch gets an easier/different test set. Ground-truth outcomes for this population come from the evaluation view (`obs_end_date = 84`, Months 49-84), never the Month-48 training view -- otherwise the longest-horizon metrics would themselves be censored for recent vintages and would reward models for matching the censoring rather than predicting defaults.
One comparison table/plot per horizon plus a summary across horizons.
(IPCW C-index considered and explicitly deferred/out of scope for now.)

## Algorithm notes
- `log_amount_lend` was dropped from the model feature set in DGP v3 (exact combination of log amount limit + log utilization; collinearity penalised the unpenalized linear arms). The DGP amount variable `amount_lend` itself is unchanged. (A GAM benchmark was considered for #3 and explicitly dropped by decision — not part of the model grid.)
- XGBoost survival uses `survival:cox` objective only (not AFT) -- revisit AFT only if `survival:cox` shows clear tie-related instability from discrete monthly time.
- XGBoost binary and XGBoost-survival are tuned independently (separate hyperparameter search, grouped CV by origination month/cohort) -- survival gradients scale differently than log-loss gradients.

## Deliverable
R `{targets}` pipeline, `.qmd` report branches as separate targets:
- `report_eda.qmd`
- `report_methodology.qmd`
- `report_results.qmd`
- `report_conclusion.qmd` (must explicitly address the hypothesis ordering above)

## Build order

### Phase A -- Simulation (current)
1. Scaffold `targets` pipeline skeleton (`_targets.R`, `R/` functions dir, `report/` qmd dir).
2. Simulation generator target: business params (`amount_limit`, `utilization_ratio`/`amount_lend`, `installments`, `grace_days`) + Weibull baseline hazard x linear/business-interaction term + prepay draw + 48mo calendar origination spread, retaining the latent uncensored event/prepay times so both observation views (training censored at 48, evaluation observed to 84) can be derived downstream -- parameterized by censoring rate + non-linearity level, branched over the 9-scenario grid.
3. Dataset-adapter: simulation output -> fixed schema (incl. maturity vs. early-prepayment vs. default distinction, oracle `S(h|x)` column), emitting the training view (censored at `train_cutoff = 48`, the only view models/tuning may touch) and the evaluation view (observed to `obs_end_date = 84`, metrics-only).
4. EDA target/report (on simulated data).
5. Out-of-time split target: train = originations in calendar months 1-36, test = originations in calendar months 37-48 (unseasoned in the Month-48 training view, fully graded to 36 months in the Month-84 evaluation view).
6. Per-horizon binary datasets (4 horizons x 2 label-construction variants) target, built from the training view (censored at 48), maturity always coded 0.
7. Fit 4 models per scenario: LR, XGBoost-binary, CoxPH, XGBoost-survival:cox (independent hyperparameter tuning for the two XGBoost variants).
8. Breslow conversion for the two survival models -> per-horizon probabilities.
9. Metrics target: AUC/KS/Brier per model per horizon per scenario per label variant, all scored against the shared test population using Month-84 (evaluation-view) ground truth, oracle column included.
10. Results + conclusion reports -- validate pipeline recovers expected ground-truth ordering across the scenario grid, and specifically examine the unseasoned-vintage test slice as the clearest demonstration of target-framing advantage.

### Phase B -- Real data (deferred until Phase A validated)
11. Sub-agent: locate Kaggle mirror of Lending Club data, confirm required fields exist, report size/path.
12. Dataset-adapter target (raw Lending Club -> fixed schema).
13. Re-run steps 4-10 on real data.

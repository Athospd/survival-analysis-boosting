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

- Generative design (Cox-type): baseline hazard (Weibull) x `exp(linear terms + interaction term)`, draw event time from it; independently draw a prepayment/censoring time per scenario's target rate; `event_time = min(event_time, prepay_time, 36mo admin censor)`. Cox PH is correctly-specified when non-linearity = 0; XGBoost's edge should only appear when non-linearity > 0 -- the controlled test of the hypothesis.
- Scale: 20,000 simulated loans/scenario, monthly time granularity, 36-month max term.
- Scenario grid: 3 censoring/early-prepayment rates (~10% / 30% / 60%) x 3 non-linearity levels (none / moderate / strong) = 9 scenarios.
- Each scenario evaluated across all 4 models x 2 label-construction variants (see below) x 4 horizons.
- Simulation output target maps into the same fixed internal schema as real data:
  `loan_id, origination_date, term_months, event_time, event_status, <features>`
- Sequencing: simulation study is built and validated FIRST. Real Lending Club sourcing (sub-agent dataset search) is deferred until pipeline + methodology are validated on simulation.

### Stage 2 (deferred): Real data
- Source: Lending Club loan-level data, maintained Kaggle mirror (to be located/confirmed by sub-agent: size, fields `issue_d`, `term`, `loan_status`, `last_pymnt_d`, FICO/grade, income, DTI, purpose, emp_length, etc.)
- Dataset-adapter target maps raw data -> the same fixed internal schema above.
- Downstream targets (EDA, modeling, metrics, reports) depend only on this schema, never on raw columns -> swapping datasets later means rewriting only the adapter.
- Features: origination-time only (exclude payment history, recoveries, anything post-origination).

## Split
Out-of-time by `origination_date`: train = earlier vintages, test = later vintages.

## Horizons
6, 12, 24, 36 months.
- Survival models: fit once on full censored data; convert to `P(default by h | x) = 1 - S(h|x)` via Breslow baseline hazard estimator, evaluated at the same horizons.

## Label construction for binary models (sensitivity branch)
Loans that prepay/are censored before horizon h are handled two ways, run as parallel branches, documented as a known bias:
1. **Exclude**: drop these loans from that horizon's binary dataset (standard, introduces selection bias).
2. **Code as 0**: label them non-default (dilutes true default rate).
Report whichever choice changes the conclusion.

## Metrics
At each horizon, for all 4 models (x 2 label-construction variants where applicable): AUC-ROC, KS statistic, Brier score. One comparison table/plot per horizon plus a summary across horizons.
(IPCW C-index considered and explicitly deferred/out of scope for now.)

## Algorithm notes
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
2. Simulation generator target (Weibull baseline hazard x linear/interaction terms, prepay/censor draw) -- parameterized by censoring rate + non-linearity level, branched over the 9-scenario grid.
3. Dataset-adapter: simulation output -> fixed schema.
4. EDA target/report (on simulated data).
5. Out-of-time split target (by simulated `origination_date`).
6. Per-horizon binary datasets (4 horizons x 2 label-construction variants) target.
7. Fit 4 models per scenario: LR, XGBoost-binary, CoxPH, XGBoost-survival:cox (independent hyperparameter tuning for the two XGBoost variants).
8. Breslow conversion for the two survival models -> per-horizon probabilities.
9. Metrics target: AUC/KS/Brier per model per horizon per scenario per label variant.
10. Results + conclusion reports -- validate pipeline recovers expected ground-truth ordering across the scenario grid.

### Phase B -- Real data (deferred until Phase A validated)
11. Sub-agent: locate Kaggle mirror of Lending Club data, confirm required fields exist, report size/path.
12. Dataset-adapter target (raw Lending Club -> fixed schema).
13. Re-run steps 4-10 on real data.

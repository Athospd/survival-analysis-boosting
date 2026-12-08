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
- Source: Lending Club loan-level data, maintained Kaggle mirror (to be located/confirmed by sub-agent: size, fields `issue_d`, `term`, `loan_status`, `last_pymnt_d`, FICO/grade, income, DTI, purpose, emp_length, etc.)
- Dataset-adapter target maps raw data -> fixed internal schema:
  `loan_id, origination_date, term_months, event_time, event_status, <origination-time features>`
- Downstream targets (EDA, modeling, metrics, reports) depend only on this schema, never on raw columns -> swapping datasets later means rewriting only the adapter.
- Features: origination-time only (exclude payment history, recoveries, anything post-origination).

## Split
Out-of-time by `origination_date`: train = earlier vintages, test = later vintages.

## Horizons
6, 12, 24, 36 months.
- Binary models: per-horizon dataset drops loans censored before horizon h (not yet matured, no event observed).
- Survival models: fit once on full censored data; convert to `P(default by h | x) = 1 - S(h|x)` via Breslow baseline hazard estimator, evaluated at the same horizons.

## Metrics
At each horizon, for all 4 models: AUC-ROC, KS statistic, Brier score. One comparison table/plot per horizon plus a summary across horizons.

## Deliverable
R `{targets}` pipeline, `.qmd` report branches as separate targets:
- `report_eda.qmd`
- `report_methodology.qmd`
- `report_results.qmd`
- `report_conclusion.qmd` (must explicitly address the hypothesis ordering above)

## Build order
1. Sub-agent: locate Kaggle mirror of Lending Club data, confirm required fields exist, report size/path.
2. Scaffold `targets` pipeline skeleton (`_targets.R`, `R/` functions dir, `report/` qmd dir).
3. Dataset-adapter target (raw -> fixed schema).
4. EDA target/report.
5. Out-of-time split target.
6. Per-horizon binary datasets (4 horizons) target.
7. Fit 4 models: LR, XGBoost-binary, CoxPH, XGBoost-survival:cox.
8. Breslow conversion for the two survival models -> per-horizon probabilities.
9. Metrics target: AUC/KS/Brier per model per horizon.
10. Results + conclusion reports.

# Methodological review — Phase A reports (`umibozu`)

**Date:** 2026-12-10
**Branch names:** the branches were renamed on 2026-12-10 for dataset
clarity — `Athospd/umibozu` → `simulated` (Phase A simulation) and
`Athospd/umibozu-phase-b` → `lending-club` (Phase B Lending Club data).
This document uses the current names throughout.
**Reviewed:** `report/report_eda.qmd`, `report/report_methodology.qmd`,
`report/report_training_evaluation.qmd`, `report/report_results.qmd`,
`report/report_conclusion.qmd` (cross-checked against `R/`, `_targets.R`,
`PLAN.md`, and the `{targets}` store).
**Branch state reviewed:** `simulated` Phase A content as checked out on
2026-12-10 (working tree that became commit `e8a87ca`, "Simulation v2").
**Reviewer:** automated review session (read-only: no pipeline code or reports
were modified).

**Branch note:** while this review was being written the working tree was switched
to `lending-club`. That branch contains the same Phase A reports with
shifted line numbers, and adds `report_real_results.qmd` (so the orphan-HTML item
in §1 is a **Phase A branch only** problem). The substantive findings below still
apply to both branches; only line references need re-mapping on `lending-club` — see
the mapping table below.

**Re-verified on `lending-club`, 2026-12-10:**

| finding | status on `lending-club` |
|---|---|
| §1 stale store | **worse** — `tar_outdated()` returns 45 targets, i.e. the entire simulation + real-data chain, not 9 |
| §1 orphan real-data HTML | **fixed** — `report/report_real_results.qmd` now exists |
| §2 grace-day origin bug | **still present** — `R/adapt.R:38` unchanged, and `R/adapt.R:126` actively *asserts* the wrong cap |
| §4.1 net vs crude oracle | **prose partly fixed** — `report_results.qmd:187-188` and `report_conclusion.qmd:85-92` now concede the oracle is not the Brier ceiling; the Aalen–Johansen oracle is still not computed |
| §8.1 "252 rows" | **still present** — `report_results.qmd:11` |
| §8.2 "~7% of loans" | **still present** — `report_conclusion.qmd:65` |
| §8.3 "five observed features" | **still present** — `report_conclusion.qmd:101` |
| §8.4 flag mis-stated | **still present** — `report_eda.qmd:179` |
| §9 methodology stub | **still present** — `report_methodology.qmd:8-12`, `:36` |
| §7.5 collinear `log_amount_lend` | re-check `R/models.R` on `lending-club` before relying on it |

## Line-number mapping (Phase A citations → `lending-club`)

| claim | Phase A ref (below) | `lending-club` ref |
|---|---|---|
| `metrics_table` has 252 rows | `report_results.qmd:11-13` | `report_results.qmd:11` |
| exclude "selected subsample" | `report_results.qmd:52-55` | `report_results.qmd:53` |
| oracle is not the Brier ceiling | `report_results.qmd:87-94` | `report_results.qmd:55-57`, `187-188` |
| AUC falls with censoring | `report_results.qmd:116-119` | `report_results.qmd:91-92` |
| "within ~0.005 AUC of oracle" | `report_results.qmd:236` | `report_results.qmd:185-186`, `50` |
| dead `wide_mean()` | `report_results.qmd:26-30` | `report_results.qmd:26` |
| "within 0.005 … oracle (0.7487)" | `report_conclusion.qmd:42-43` | `report_conclusion.qmd:42-43` |
| "label construction is the big lever" | `report_conclusion.qmd:49-53` | `report_conclusion.qmd:52`, `143-144` |
| "interaction affects ~7%" | `report_conclusion.qmd:65` | `report_conclusion.qmd:65` |
| "log-linear in five features" | `report_conclusion.qmd:114-116` | `report_conclusion.qmd:101` |
| "calibrated to selected population" | `report_conclusion.qmd:124-130` | `report_conclusion.qmd:111`, `116` |
| last vintage has exactly 36 months | `report_training_evaluation.qmd:80-83` | `report_training_evaluation.qmd:82-83` |
| flag = `util>0.9 & grace>=45` | `report_eda.qmd:202` | `report_eda.qmd:179` |
| methodology stub | `report_methodology.qmd:8-12`, `:36` | same |

**Read this first:** §1 is blocking. Until the store is rebuilt and the reports
re-rendered, no number in `report_results` / `report_conclusion` can be trusted,
and several findings below cannot be quantified precisely. Fix §1, then re-check
§5 and §8, whose numbers will move.

---

## 1. Blocking: the reported numbers are not what the reports say they are

`targets::tar_outdated()` flags nine targets on the Phase A state, including the
entire metric chain (it flags **45** — effectively everything — on
`lending-club`):

```
fits_logistic, fits_xgboost_binary, survival_predictions_all,
survival_crude_predictions_all, all_predictions, metrics_table,
intervals_table, report_results, report_conclusion
```

The stored predictions are keyed to the wrong population:

| check | result |
|---|---|
| `all_predictions` rows | 1,612,764 over 44,799 distinct loans (24.9% of 180,000) |
| prediction rows whose loan is in the **training** months 1–36 | **1,210,068 (75.0%)** |
| prediction rows whose loan is in the documented OOT test months 37–48 | **402,696 (25.0%)** |
| `training_test_all` / `evaluation_test_all` id sets | identical, 44,982 loans, months 37–48 |

So the cached predictions scored by `metrics_table` cover a **random ≈25%
subsample spanning all 48 origination months**; three quarters of them are
*training* loans. That is an in-sample/random split, not the out-of-time split
asserted at `report_results.qmd:11-14` and analysed throughout
(`report_results.qmd:186-221`, `report_training_evaluation.qmd`). Per-group `n`
in the diagnostics is ≈1,243, not the ~5,000 test loans.

Consequences:

- Every number in `report_results.qmd` and `report_conclusion.qmd` is
  unreproducible from the current tree.
- The "unseasoned vintage" argument — the study's central claim to a
  survival-framing advantage — is computed on loans that were mostly *trained
  on*.

Related provenance gaps:

- The working tree had uncommitted changes to `R/adapt.R`, `R/config.R`,
  `R/models.R`, `R/simulate.R`, `PLAN.md`, `report/report_eda.qmd` — the reports
  did not correspond to any committed code at review time.
- On the Phase A branch, `report/report_real_results.html` and
  `_targets/objects/real_*` existed, but there was **no `report_real_results.qmd`
  and no real-data pipeline code** in `R/` or `_targets.R`. Orphan artifact;
  contradicted `PLAN.md:54` and the README ("Phase B deferred"). On
  `lending-club` the source now exists.

**Fix:** clean `tar_make()` + re-render, then freeze a commit hash and
`sessionInfo()` into each report.

---

## 2. A real leakage bug: the follow-up cap uses the wrong time origin

The survival clock starts at first payment (`R/simulate.R:108`):
`first_due_date = origination_date + grace_days` — the EDA says so explicitly
(`report_eda.qmd:61-63`).

The adapter computes follow-up **from the origination month**
(`R/adapt.R:38`): `followup_months <- calendar_end - simulated$origination_month`.

So follow-up is overstated by `grace_days/30 ∈ {0.5, 1, 1.5, 2}` months.
Measured:

- 5,143 loans (2.86% of all) have an outcome visible **only** because of the
  mismatch; 1,512 of those are defaults.
- Inside the train split: **3,199 loans, 655 defaults** enter the binary labels
  as observed events when they should have been censored at the cap.
- The over-grant is **differential**: longer grace → more extra follow-up, and
  grace is positively correlated with latent risk (`grace_z_slopes`,
  `R/config.R:78`). It therefore selectively reveals high-risk outcomes.
- At grading, `report_training_evaluation.qmd:80-83` claims the last vintage has
  "exactly 36 months … exactly the maximum horizon". With a 60-day grace it
  really has **34–35.5 months**, so h=36 truth for the last ~2 vintages is not
  fully determined.

This undermines the invariant the design leans on ("no post-48 leakage into
training", `R/adapt.R:46-54`, `report_training_evaluation.qmd:136-163`). The
existing leakage checks cannot catch it because they compare `event_time` to the
same wrong `followup_months`.

**Fix:** `followup = calendar_end - (origination_month + grace_days/30)` (or move
the whole calendar to days from `first_due_date`), and assert against the latent
calendar date of the outcome, not against the derived cap.

---

## 3. Design: the simulation cannot actually test the stated hypothesis

**3.1 The nonlinearity is an amplifier on already-risky profiles.**
`docs/risk_directions.md:46-51` states it outright: "the interaction is purely an
*amplifier* on already-risky borrowers — it never makes a safe profile risky."
All components of the flag (utilization, grace, bureau) are already main effects
in the linear predictor (`R/config.R:47-55`). An interaction that only inflates
the hazard of the group a linear model already ranks at the top cannot change the
**ordering** — which is exactly what AUC measures. Boosting's "edge" is therefore
structurally capped at +0.0028, and the headline ranking is decided in the third
decimal. AUC is the wrong primary metric for this manipulation; testing
"boosting extracts more signal" needs either an interaction that *reorders* risk
or a metric sensitive to the absolute-hazard change (calibration, KS, lift at a
fixed approval rate, expected loss).

**3.2 Prepayment is covariate-independent by construction.**
`R/simulate.R:132-133` draws `prepay_time <- rexp(n, rate)` with a single scalar
per scenario. Therefore:

- censoring is **non-informative**, removing the main theoretical reason survival
  models should win;
- the censoring-rate axis cannot interact with risk, so "no model's advantage
  grows systematically with censoring rate" (`report_results.qmd:116-119`) is a
  **design tautology**, not a finding;
- the exclude-variant failure is a base-rate artefact, not realistic selection
  (see §5).

**3.3 No vintage drift, no time-varying effects, no PH violation, no
rate/prepayment coupling.** Yet the two-date design exists to model vintage
seasoning. The one mechanism the calendar is built to exercise is absent from the
DGP.

**3.4 No power/MDE, no Monte Carlo replication.** One seed per scenario, so Monte
Carlo error and design heterogeneity are confounded (§6.1). There is no
statement of the smallest effect the design can detect — which matters because
the answer is "they are all within 0.005".

**3.5 The linear benchmark is deliberately crippled.**
`fit_logistic_regression` (`R/models.R:94-112`) and `fit_coxph`
(`R/models.R:168-184`) are **unpenalized, untuned, spline-free,
interaction-free**, with 8 raw features including an algebraically redundant one
(§7.5). The conclusion "boosting does not meaningfully beat a linear model"
(`report_conclusion.qmd:66-73`) is therefore a claim about *this* LR, not about
linear models. A ridge/spline/GAM benchmark is the minimum honest comparison.

---

## 4. Estimand: the oracle is the wrong ceiling, and the framing contrast is unpaired

**4.1 The oracle is net risk; the truth is crude incidence.**
`R/adapt.R:56-59` computes `S(h|x)` from the Weibull DGP (net survival).
`R/metrics.R:132-144` scores against `y = 1{default by h}`, which codes
prepaid/matured/censored-before-h as 0 (crude incidence). So "crude variants beat
the oracle on Brier" (`report_results.qmd:87-94`;
`report_conclusion.qmd:80-92`) is not evidence: the achievable ceiling for the
scored estimand is the **Aalen–Johansen CIF under the true cause-specific
hazards**, which is never computed. Until it is, the oracle column mixes
estimands and "within 0.005 of the oracle" is not interpretable.

**4.2 The competing-risks update is unpaired.** `paired_auc_differences`
(`R/metrics.R:164-211`) contains 7 contrasts but **no crude-vs-binary
contrast**, and `interval_contrasts` (`R/intervals.R:104-131`) has none either.
Yet `report_conclusion.qmd:87-92` concludes survival framing is "no longer
behind — tied-to-slightly-ahead" from unpaired means (crude 0.7506/0.7512 vs
binary 0.7492; Brier 0.1081/0.1070 vs 0.1078/0.1089).

**4.3 The bottom line contradicts the document's own crude results.**
`report_conclusion.qmd:153-167` says "survival framing is if anything slightly
behind under crude-incidence scoring" — but the crude variants in the same report
are *ahead* on AUC and equal-best on Brier.

**4.4 Only a single-horizon binary AUC.** No C-index, no time-dependent AUC, no
integrated Brier score, no calibration slope/intercept, no reliability diagrams.
A study about *survival vs binary framing* that evaluates survival models only
through converted single-horizon probabilities tests a narrow slice of the claim.

---

## 5. The Brier "first-order effect" is a base-rate artefact, mis-diagnosed as selection bias

`R/labels.R:32-36`: the `exclude` variant drops rows with `event_time <= horizon`
and status prepaid/censored. Because prepayment is covariate-independent, that
drop is **ignorable for the conditional risk**; what it changes is the **prior**:

```
P(D_h | kept) = P(D_h) / P(kept)
```

Measured training prevalence (from the up-to-date `binary_datasets` target):

| h | exclude (n) | code0 (n) | shared test prevalence |
|---|---|---|---|
| 6 | 0.1005 (117,599) | 0.0875 (135,018) | 0.0884 |
| 12 | 0.1949 (103,745) | 0.1497 (135,018) | 0.1512 |
| 24 | 0.3532 (78,690) | 0.2058 (135,018) | 0.2176 |
| 36 | **0.4168 (71,103)** | 0.2195 (135,018) | 0.2455 |

At h=36 the exclude branch drops 47.3% of rows — all of them non-defaults by h —
so its target prior is ~1.9× the graded one. Consequences:

1. The report's explanation ("trained on a **selected subsample**" /
   "calibrated to the selected training population", `report_results.qmd:52-55`,
   `report_conclusion.qmd:124-130`) is mis-specified: this is a
   **prior/intercept shift**, not covariate selection. Evidence: the Brier gap is
   0.0003 at h=6 and explodes at h=24/36 exactly as the dropout fraction grows.
2. A single logit shift toward the test prevalence removes most of it. Diagnostic
   on the (stale, see §1) cached predictions at h=36: Brier 0.2548 → **0.1954**
   after intercept recalibration (code0: 0.1516 → 0.1498).
3. The numbers fall below no-skill. Using the report's own figures and the
   observed prevalence, the best constant predictor has Brier
   `p(1-p)` = 0.0806 / 0.1283 / 0.1703 / **0.1852** at h=6/12/24/36, while the
   exclude LR scores 0.0591 / 0.1037 / 0.1733 / **0.2402** — i.e. *worse than the
   intercept-only model at h=24 and h=36*. A ranking that puts it "last on Brier"
   is measuring a scoring convention, not a model.

Symmetrically, the code0 models are **also miscalibrated** (mean predicted 0.208
vs observed 0.246 at h=36 in the cached run; training prevalence 0.2195 < test
0.2455). The report treats code0 as correctly specified because it "match[es] the
ground-truth coding" (`report_results.qmd:53-55`) — matching the *rule* is not
matching the *rate*. So "label construction is the one first-order effect"
(`report_conclusion.qmd:49-53`) is, in substance, "two label conventions shift
the intercept in opposite directions".

**Fix:** report mean-predicted vs observed, calibration slope/intercept and
log-loss; apply a prior correction (or recalibrate on a holdout) before any Brier
ranking; never rank models on Brier if one is below the intercept-only baseline.

---

## 6. Statistical inference

**6.1 The "scenario is the replication unit" interval is invalid.**
`R/intervals.R:77-101` averages over horizons within scenario, then takes a *t*
interval over 9 scenarios. But the 9 scenarios are a **3×3 factorial design**
with systematically different effects, not exchangeable replicates. The
resulting interval (df=8) measures the spread of the marginal effect *across the
design*, not uncertainty about it. For contrasts that vary by nonlinearity
(XGB−LR = −0.0012 / +0.0003 / +0.0028) the pooled interval is uninterpretable.
Use a factorial model (censoring × nonlinearity, scenario as random effect), or
replicate seeds per cell and derive Monte Carlo error.

**6.2 No Monte Carlo replication.** One seed per scenario, so the reported SDs
(e.g. 0.0082 for the headline contrast) mix seed noise with design heterogeneity
and cannot be decomposed. Standard practice: many independent replicates per
cell, MC standard errors separate from design effects.

**6.3 The tuning objective is confounded with the headline metric.**
`R/models.R:128-139` tunes/early-stops XGB-binary on **AUC**, while
`R/models.R:202-218` tunes/early-stops XGB-survival on **`cox-nloglik`**. The
binary arm is optimized for the reported metric and the survival arm is not —
inside the exact contrast the study is about. Tune both on a common out-of-fold
criterion (e.g. horizon-specific Brier after Breslow conversion), or state the
asymmetry explicitly in the reports.

**6.4 Grouped CV is interleaved, not forward-chaining.** `R/models.R:47-49`:
`folds <- ((origination_month - 1) %% 3) + 1`. Each fold mixes month-1 (47 months
follow-up) and month-36 (12 months) vintages, while the label rate varies from
0.10 (h=6) to 0.42 (exclude, h=36). The CV therefore does not mimic the
forward-in-time deployment the OOT split exists to emulate. Use
contiguous/expanding-window folds.

**6.5 Multiple comparisons.** 9 prespecified contrasts × 4 horizons × 2 metrics,
no multiplicity control and no preregistration beyond the code listing.

**6.6 Model-fitting uncertainty is acknowledged but not addressed**
(`report_conclusion.qmd:142-148`); DeLong intervals treat the fitted scores as
fixed.

---

## 7. Missing sanity checks and specification issues

**7.1 No parameter recovery.** "CoxPH is correctly specified at nonlinearity =
none" is asserted (`PLAN.md:28,41`, `report_eda.qmd:108-128`) but never *shown*.
The core credibility move of a simulation study is to refit CoxPH and compare
β̂ to the true `eta_coefs` (`R/config.R:47-55`) with CI coverage, plus the
estimated baseline vs the true Weibull. Without it, "the pipeline recovers the
designed ground-truth contrasts" (`report_conclusion.qmd:155`) is unsupported.

**7.2 No crude oracle** (§4.1); **no null/benchmark model** (intercept-only,
flag-only); **no demonstration that XGB learned the interaction** (partial
dependence / importances), so the "boost wins under nonlinearity" mechanism is
inferred from 0.0028 AUC.

**7.3 Ties.** Monthly `ceiling()` times with ~5,000 loans/bin give heavy ties;
Breslow (`R/breslow.R:26-29`) underestimates the baseline. Efron or a
discrete-time cloglog model is the natural choice given the discretisation. It is
listed as a limitation but never quantified.

**7.4 `iteration_range` indexing.** `R/models.R:72-78` calls
`predict(..., iteration_range = list(1L, best_iter))`. xgboost's `iteration_range`
is 0-based half-open, so this drops the first tree and includes `best_iter - 1`
trees. Verify the convention — it perturbs the fold AUC/score used for tuning.

**7.5 `log_amount_lend` is algebraically redundant.** `MODEL_FEATURES`
(`R/models.R:17-21`) includes `log_amount_lend = log(amount_limit ×
utilization_ratio)`, an exact combination of two other predictors, and it is
**not in the DGP** (`eta_coefs` has no such term). In unpenalized
`glm`/`coxph` this produces severe collinearity and unstable coefficients for
the linear arms — penalizing exactly the models the study is trying to treat
fairly. Drop it, or penalize.

---

## 8. Factual errors and internal inconsistencies in the reports

| # | location | claim | actual |
|---|---|---|---|
| 8.1 | `report_results.qmd:11-13` | `metrics_table` has **252 rows** | **324** (9 scenarios × 9 combos × 4 horizons) — stale since crude variants were added |
| 8.2 | `report_conclusion.qmd:65` | "the interaction affects **~7%** of loans" | **10.6%**. 7.6% is *only* the first OR-clause (`util>0.9 & grace≥45`); the second clause (`bureau<620 & util>0.75`) adds 3.0% (both: 2.8%) |
| 8.3 | `report_conclusion.qmd:114-116` | DGP is "log-linear in **five** observed features" | **7** terms in `eta_coefs`; the models use **8** columns. `report_eda.qmd:123-128` also describes `amount_lend` as a derived feature, contradicting its own count |
| 8.4 | `report_eda.qmd:202` | flag defined as "util>0.9 & grace>=45" | omits the second OR-clause, i.e. ~30% of the flagged group |
| 8.5 | `report_conclusion.qmd:42-43` | "all within 0.005 of each other and of the oracle (0.7487)" | At h=6 XGB-binary (0.7298) is **0.0056 below** the oracle (0.7354); at h=36 crude CoxPH (0.7774) is **0.0091 above** the net oracle (0.7683). Pooled means hide crossing orderings: XGB-binary is **worst** at h=6/12 and best-tier at h=24/36 |
| 8.6 | `report_results.qmd:236` | "every fitted model is within ~0.005 AUC of the oracle ceiling" | gaps are **negative** at h=24/36 (§4.1) |
| 8.7 | `report_training_evaluation.qmd:80-83` | last vintage has "exactly 36 months … exactly the maximum horizon" | 34–35.5 months (§2) |
| 8.8 | `report_results.qmd:116-119` | AUC "falls modestly as censoring grows — roughly equally for all models" | tautological given covariate-independent prepayment (§3.2) |

Also: `wide_mean()` (`report_results.qmd:26-30`) is dead code; the label on
`report_results.qmd:82-84` says "all horizons" while silently aggregating across
them.

---

## 9. Reporting gaps

1. **`report_methodology.qmd` is a stub** (`:8-12`, `:36` TODO). The documents
   that are supposed to carry the methodology contain none: no description of
   the CV scheme, tuning grid, Breslow conversion, Aalen–Johansen estimator,
   metric definitions, or leakage checks. Given that the study's value
   proposition is methodological rigour, this is the largest *reporting* gap —
   and it is why several issues above are invisible to a reader.
2. **Hard-coded numbers in prose.** `report_conclusion.qmd` quotes 0.7506 /
   0.7512 / 0.7487 / 0.0036 / "19 of 36" etc. as literals, contradicting the
   stated principle that "the document cannot drift from the configuration"
   (`report_eda.qmd:11-15`).
3. **No calibration evidence** despite the Conclusion being entirely about
   calibration — no reliability diagram, no slope/intercept, no log-loss.
4. No full metrics appendix (only means), no per-scenario table, no sign test for
   the 19/36 "coin flip".
5. No `sessionInfo()`, package versions, commit hash, or artifact provenance; the
   orphan real-data HTML (§1).
6. No decision-relevant framing (approval rate, expected loss, population
   stability), which is the actual business question in credit risk.
7. The reports never state that training (months 1–36) dominates the loan pool
   (~75%), making this a small-sample OOT test, nor give its precision.

---

## 10. Prioritised remediation roadmap

**Must fix before the conclusions are credible**

1. Clean rebuild; verify `tar_outdated()` is empty; re-render; commit. Reconcile
   or remove the orphan real-data report.
2. Fix the grace-day/`followup_months` time-origin bug and re-derive both views;
   quantify how many labels change.
3. Recompute the oracle for the **crude** estimand (Aalen–Johansen under the true
   hazards).
4. Recalibrate (prior correction) or report calibration for the binary arms
   before any Brier ranking; add log-loss and reliability diagrams. Restate or
   withdraw the "exclude selection bias is the big lever" conclusion.
5. Add the paired crude-vs-binary contrasts and reconcile §4.3.

**Design changes needed to test the hypothesis at all**

6. Make the nonlinearity **reorder** risk (or add a metric sensitive to absolute
   hazard: calibration, KS, lift at a fixed approval rate, expected loss).
7. Make prepayment depend on covariates/rates (informative censoring) and add
   vintage drift; otherwise state plainly that the design cannot speak to
   censoring or seasoning.
8. Add a penalized/spline linear benchmark; drop `log_amount_lend`.
9. Multiple seeds per cell; factorial inference rather than a t-interval over 9
   mixed DGPs.
10. Align the tuning objective across arms (or report both).

**Reporting**

11. Write the methodology report; replace hard-coded prose with inline values;
    add parameter-recovery and calibration appendices.

---

## Appendix — how to verify each claim

Run from the repo root in R (reads the `{targets}` store; no targets are built).
The store must be the one produced by the Phase A branch state described above.

```r
library(targets); tar_source()

# §1 — stale chain and wrong prediction population
tar_outdated()
pr <- tar_read(all_predictions); tt <- tar_read(training_test_all)
tr <- tar_read(training_train_all)
nrow(pr); length(unique(pr$loan_id))
sum(pr$loan_id %in% tt$loan_id) / nrow(pr)   # ~0.25 -> test months
sum(pr$loan_id %in% tr$loan_id) / nrow(pr)   # ~0.75 -> training months

# §2 — grace-day time-origin mismatch
sim <- tar_read(simulated_all)
cap_used    <- 48 - sim$origination_month
cap_correct <- cap_used - sim$grace_days / 30
extra <- sim$outcome_time_latent > cap_correct &
         sim$outcome_time_latent <= cap_used
sum(extra)                                              # 5143
sum(extra & sim$outcome_status_latent == "default")     # 1512
in_train <- sim$origination_month <= 36
sum(extra & in_train)                                   # 3199
sum(extra & in_train & sim$outcome_status_latent == "default")  # 655

# §3 / §8.2 — interaction flag prevalence and its two clauses
mean(sim$interaction_flag)                              # 0.1059
a <- with(sim, utilization_ratio > 0.9 & grace_days >= 45)
b <- with(sim, bureau_score < 620 & utilization_ratio > 0.75)
mean(a & !b); mean(!a & b); mean(a & b)                 # .0484 .0299 .0277

# §5 — exclude-variant base-rate shift
bin <- tar_read(binary_datasets_all)
for (h in c(6L, 12L, 24L, 36L)) {
  ex <- bin[bin$horizon == h & bin$variant == "exclude", ]
  c0 <- bin[bin$horizon == h & bin$variant == "code0", ]
  cat(h, mean(ex$label), nrow(ex), mean(c0$label), nrow(c0), "\n")
}

# §8.1 — row count
nrow(tar_read(metrics_table))                           # 324, report says 252

# §8.5 — per-horizon oracle gaps
mt <- tar_read(metrics_table)
a <- aggregate(auc ~ model + variant + horizon, mt, mean)
print(reshape(a, idvar = c("model","variant"), timevar = "horizon", direction = "wide"))
```

For the recalibration diagnostic in §5, shift each prediction set by one logit
constant so its mean equals the observed test prevalence and recompute Brier.
Note that this diagnostic currently runs on the stale predictions from §1 and
must be repeated after the rebuild.

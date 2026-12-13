# Final report — does survival framing or boosting win?

**Study:** Phase A simulation (90 replicated datasets: 3 censoring levels × 3
nonlinearity levels × 10 seeds). Two log-date design: models train only on
information available at month 48; months 49–84 grade them.

## The question

> `LR < XGBoost(binary) ?⋛? CoxPH < XGBoost(survival:cox)`

Boosting extracts more signal; survival framing uses time-to-event and
censoring. Which effect dominates?

## Verdict

**Neither. The hypothesized ordering is not recovered.** The four core
models sit within 0.003 AUC of each other pooled. What actually decides
the ranking is neither framing nor algorithm — it's **whether the model's
estimand matches the scoring rule**. Once survival models are scored on
the quantity they should predict (crude default incidence, with
prepayment as a competing risk), they move from last to first.

## Scoreboard (pooled AUC / Brier)

| Model | AUC | Brier |
|---|---:|---:|
| XGBoost survival crude (CIF) | **0.8238** | **0.1175** |
| CoxPH crude (CIF) | 0.8228 | 0.1194 |
| Logistic regression (code0) | 0.8212 | 0.1217 |
| XGBoost binary (code0) | 0.8210 | 0.1206 |
| CoxPH (net risk) | 0.8192 | 0.1221 |
| XGBoost survival:cox (net risk) | 0.8182 | 0.1217 |
| *Crude-incidence oracle (ceiling)* | *0.8302* | *0.1125* |

## Three findings

**1. Framing vs algorithm: a draw, and the sign flips with horizon.**
XGBoost-binary beats CoxPH at 36 months (+0.004 to +0.012, every
nonlinearity level) but loses at 6 months. Pooled, the headline
contrast is +0.002 — an average of opposite effects. Anyone reporting
only the pooled number would be telling a story the data don't support.

**2. The estimand is the real lever.** Ground truth codes
prepaid-before-horizon loans as non-defaults (crude incidence). Binary
`code0` models train on exactly that coding; net-risk survival models
predict a different quantity and are structurally penalized — even the
net-risk oracle loses on Brier. The competing-risks (crude CIF)
variants fix the mismatch: crude-minus-net gains reach +0.008…+0.016 AUC
at 36 months and resolve the Brier gap. *Matching the estimand beat
every algorithmic choice in this study.*

**3. Boosting only pays where nonlinearity was planted.** XGBoost minus
logistic regression goes −0.003 (linear DGP) → ≈0 (moderate) → +0.007
(strong, with the reordering interaction flag). At `none`, CoxPH is
correctly specified and everything sits within ~0.004 AUC of the oracle.
The design works as intended — the effect is real but conditional, and
small pooled over levels.

## Label construction: a cautionary tale

Dropping ambiguous rows (`exclude`) looks catastrophic on raw Brier
(0.137–0.140 vs ~0.121). It is mostly a **base-rate artefact**: exclusion
inflates the training prior (mean prediction 0.46 vs 0.30 prevalence at
36 months); intercept recalibration collapses the gap from ~0.017 to
~0.002–0.004. On AUC the variants barely differ. The earlier "selection
bias is the big lever" claim is withdrawn — report recalibrated Brier,
or be misled by your own labels.

## Verification

The study's machinery was audited end-to-end (issues #1–#10, #12, #14,
#17, #27): planted hazard/prepayment coefficients recovered by
diagnostic refits, designed risk directions confirmed 7/7 in the data
(`report_risk_directions`), crude-incidence oracle above every fitted
model, factorial inference over 10 seeds/cell with Holm-adjusted
significance (achieved MDE₈₀ ≈ 0.001–0.002 AUC at 36 months).

## Caveats

- **One DGP family** (Weibull PH, 7 features). Effect sizes are DGP
  artefacts; Phase B (real Lending Club data) is the external check.
- **Plain linear benchmark**: unpenalized LR/CoxPH, no spline/GAM arm
  (dropped by decision) — the algorithm contrast measures interaction
  recovery against *this* benchmark, and the planted nonlinearity is a
  three-way conjunction only depth-≥3 trees can represent.
- **PH constraint**: CoxPH and `survival:cox` hold coefficients constant
  over duration — harmless here (DGP is PH), a stated limitation on real
  data, where discrete-time hazard boosting (GBST-style) is the natural
  stronger survival arm.
- No IPCW net-risk metric yet; crude-incidence scoring is the headline
  estimand throughout.

## Bottom line

> **Algorithm choice didn't matter much (±0.003 AUC). Framing mattered
> only through the estimand: predict crude incidence — with prepayment
> as a competing risk — and survival models lead; predict net risk and
> they trail. Boosting earns its keep exclusively where real
> nonlinearity exists (+0.007 AUC at strong nonlinearity, negative at
> none).**

Full detail: `report/report_results.qmd`, `report/report_conclusion.qmd`,
`report/report_methodology.qmd` (incl. external comparisons to Bai et al.
2021, Dirick et al. 2017, Djeundje & Crook 2019).

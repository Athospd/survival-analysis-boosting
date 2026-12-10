# Risk directions in the simulation — hand-off note

For: videomaker narration/graphics.
Context: Phase A simulation study (`Athospd/umibozu` branch), DGP v2.
Every borrower has a hidden risk level ("latent risk"). Riskier
borrowers look different on every observable below, and each variable
pushes default risk in the direction shown. All arrows were audited
for consistency between how the variable is generated and how it
affects the default hazard.

## Variable-by-variable directions

| Variable | Riskier borrower (hidden risk ↑) | Effect on default risk |
|---|---|---|
| Credit utilisation (`utilization_ratio`) | Uses more of their credit limit | Higher utilisation → higher default risk |
| Loan amount offered (`amount_limit`) | Offered a *smaller* limit | Larger limit (income/affordability signal) → *lower* default risk |
| Loan term (`installments`) | Chooses/is given a longer term | Longer term → higher default risk |
| Grace days (`grace_days`) | Longer grace period before first payment | Longer grace → higher default risk |
| Bureau score (`bureau_score`, FICO-like 320–850) | *Lower* score | Lower score → higher default risk |
| Interest rate (`int_rate`, % p.a.) | Charged a *higher* rate | Higher rate → higher default risk (the lender's price already encodes their risk view; also a heavier payment burden) |
| Credit card spending (`credit_card_spend`) | Spends more on cards | Higher spend → higher default risk (modelling assumption: distress/revolving spending, not income) |

Plain-language summary for narration: *"The riskiest borrowers borrow
almost to their limit, take long terms with long grace periods, carry
low bureau scores, pay high interest rates, and still spend heavily
on their cards — and every one of those traits independently raises
the chance of default."*

## The interaction (non-linearity) — why it is stronger now

Two combinations are extra dangerous, beyond the sum of their parts.
The log-hazard boost is 0 (none), +0.8 (moderate), +1.6 (strong) —
i.e. flagged borrowers' default hazard is multiplied by ~2.2×
(moderate) or ~5× (strong):

1. **Very high utilisation (>90%) together with long grace (≥45 days)**
2. **Weak bureau score (<620) together with high utilisation (>75%)**

either condition flags the loan (about 11% of borrowers).

Verified gradient (share defaulting within 36 months, smoke run):

- Flagged borrowers: 59% (none) → 77% (moderate) → 88% (strong)
- Everyone else: ~20% at every level

So the interaction is purely an *amplifier* on already-risky
borrowers — it never makes a safe profile risky. That asymmetry is
the point of the study design: at `none`, a linear model (CoxPH) is
correctly specified; only the flagged subgroup's extra risk is what
flexible/boosted models can exploit, and only when the interaction
level is turned up.

## Two interpretation caveats for the script

- **Interest rate is a marker, not (only) a cause.** In the DGP the
  rate is generated from the borrower's hidden risk, so "higher rate
  → higher default risk" partly means "the lender already priced in
  the risk." Avoid narrating it as pure causation ("high rates cause
  defaults") — "high rates reveal the lender's risk assessment (and
  add payment burden)" is accurate.
- **Card spending direction is an assumption.** We model heavy card
  spending as a distress signal. One could argue the opposite
  (spending ∝ income), but generation and hazard use the same
  direction throughout, so internally the story is consistent.

## Technical appendix (for fact-checking)

- Generation: latent risk z shifts every feature above (amount limit
  log-mean −0.35·z; utilisation Beta mean `plogis(0.1+1.1z)`; term and
  grace categorical log-weight slopes increasing in z; bureau
  700−45·z+N(0,35) clipped [320,850]; interest rate 11+3.2·z+N(0,1.5)
  clipped [4,32]; log card spend 6.2+0.4·z+N(0,0.5)).
- Hazard log-loadings: utilisation +1.4, log amount limit −0.30,
  installments +0.015/mo, grace +0.012/day, bureau −0.25/100pts,
  int_rate +0.025/pt, log card spend +0.15/SD; interaction γ ∈ {0, 0.8, 1.6}.
- Empirical correlations with z (smoke run): bureau −0.79,
  int_rate +0.91, log card spend +0.62.
- Code: `R/config.R` (parameters), `R/simulate.R` (generation + hazard).

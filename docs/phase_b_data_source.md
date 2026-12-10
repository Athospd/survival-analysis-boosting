# Phase B Step 11 — Lending Club data source

Status: dataset located, fields confirmed, and the Hugging Face copy
**downloaded and verified locally** (2026-12-09, results below). Work
is on branch `Athospd/umibozu-phase-b`; the simulated pipeline on
`Athospd/umibozu` is untouched. Raw file lives in `data/` (gitignored),
never committed.

## Recommended source

**Primary (Kaggle): `wordsforthewise/lending-club`**
("All Lending Club loan data", Nathan George)
https://www.kaggle.com/datasets/wordsforthewise/lending-club

- License: CC0 public domain; last updated 2019-04-10 (v3); ~120k downloads.
  The author notes he can no longer update it (LendingClub TOS gate),
  so "maintained" means stable/canonical, not current beyond 2018Q4.
- Contents (per description + author's preprocessing repo
  https://github.com/nateGeorge/preprocess_lending_club_data):
  separate accepted/rejected files; accepted file carries FICO scores
  (only available in accepted loans) and has `%` stripped from
  `int_rate`/`revol_util`. Expected accepted filename:
  `accepted_2007_to_2018Q4.csv.gz` **[confirm in-Kaggle via
  `kagglehub.dataset_list_files` after auth]**.
- Access requires a Kaggle API token
  (`kagglehub.login()`, `KAGGLE_API_TOKEN`, or `%USERPROFILE%\.kaggle\kaggle.json`
  from https://www.kaggle.com/settings/api). Not present on this
  machine at Step-11 time (no kaggle CLI, no `kagglehub`).
- Size reports disagree (Kaggle list API ~1.36 GB vs view API ~0.65 GB);
  treat download size as unverified until fetched.

**Immediate fallback (no auth, verified available): Hugging Face mirror**
`codesignal/lending-club-loan-accepted`
https://huggingface.co/datasets/codesignal/lending-club-loan-accepted

- Direct file: `accepted_2007_to_2018Q4.csv` (1,675,133,810 bytes,
  HTTP 200 + Range verified), CC0-1.0. Accepted loans only (no rejected
  file, no data dictionary) — sufficient for this project, which
  analyses issued loans only.

**Later-coverage alternative:** `ethon0426/lending-club-20072020q1`
(consolidated to 2020Q3; license text unverified in its description).

## Fields confirmed present (accepted file header, verified live)

`id, member_id, loan_amnt, funded_amnt, funded_amnt_inv, term,
int_rate, installment, grade, sub_grade, emp_title, emp_length,
home_ownership, annual_inc, verification_status, issue_d, loan_status,
pymnt_plan, url, desc, purpose, title, zip_code, addr_state, dti,
delinq_2yrs, earliest_cr_line, fico_range_low, fico_range_high, …,
total_pymnt, …, last_pymnt_d, last_pymnt_amnt, next_pymnt_d,
last_credit_pull_d, last_fico_range_high, …`

All PLAN.md Stage-2 requirements are present: `issue_d` ✓, `term` ✓,
`loan_status` ✓, `last_pymnt_d` ✓, `grade`/`sub_grade` ✓,
`annual_inc` ✓, `dti` ✓, `purpose` ✓, `emp_length` ✓, plus
`fico_range_low/high`, `int_rate`, `loan_amnt`/`funded_amnt`.

Caveat: header verified on the Hugging Face copy of the identically
named file; byte-identity of the Kaggle `.csv.gz` schema is
**unverified** — re-check the header on whichever file Step 12 ingests.

## Mapping to the fixed internal schema (Step 12 preview)

| Internal schema | Lending Club source | Notes |
|---|---|---|
| `loan_id` | `id` | unique per loan |
| `origination_date` | `issue_d` (`%b-%Y`, e.g. `Dec-2015`) | month precision only; use day=01 |
| `first_due_date` | derived: `issue_d` + grace | LC has no grace_days; grace is ~15 days until first payment is due — adapter must choose a convention (e.g. first_due = issue month-end + 15d) and document it; survival clock is monthly anyway |
| `installments` | `term` (`" 36 months"`/`" 60 months"` text) | parse integer; only 36/60 expected — verify |
| `event_time` (months) | from `loan_status` + `last_pymnt_d` − `issue_d` | Charged Off/Default = event; Fully Paid = matured if term completed; Current/Late/In Grace = censored at last payment. **Enumerate distinct `loan_status` values at ingest before fixing this rule** |
| `event_status` | derived (default/prepaid/matured/censored) | LC has no prepayment flag. Verified: Fully Paid loans overwhelmingly pay off *early* (median 14 months before term for 36m loans, 41 for 60m; only ~5%/1% end exactly at term+1, the on-schedule pattern). Step 12 convention to fix: Fully Paid with `last_pymnt − issue ≥ term` (allowing the +1 first-payment lag) = matured, earlier = prepaid |
| features | `loan_amnt`/`funded_amnt` (amount), `grade`/`sub_grade`, `fico_range_low/high` (midpoint), `annual_inc`, `dti`, `purpose`, `emp_length`, `int_rate` | origination-time only; exclude `last_*`, `total_pymnt*`, recoveries, `out_prncp` etc. |

Two-date logic (PLAN.md): pick a historical `train_cutoff` month
strictly before the data snapshot (`last_credit_pull_d` max ≈ file
vintage); originations after the cutoff graded only with outcomes
observed to snapshot. With issue coverage to 2018Q4 and a 2019
snapshot, a cutoff ~36 months before snapshot gives the last test
vintage full max-horizon follow-up — exact dates set in Step 12 from
the verified `issue_d`/`last_pymnt_d` ranges.

## Known quirks to handle at ingest

- Raw LC quarterly files have a banner line above the header; the
  concatenated Kaggle/HF file has a clean single header (verified).
  Defensively drop any `id == "id"` rows anyway.
- `term` has a leading space (`" 36 months"`).
- Dates are month-year strings (`%b-%Y`); no day precision.
- `fico_range_*` are band bounds (e.g. 675/679), not exact scores.
- `int_rate` already float-cleaned in this mirror — do not re-strip `%`.
- Coverage is issued loans 2007–2018Q4 (accepted file only); rejected
  loans are a separate file and out of scope (never issued).

## Local verification (Hugging Face download, 2026-12-09)

Downloaded `accepted_2007_to_2018Q4.csv` to
`data/raw_lending_club/` (1,675,133,810 bytes — exactly the HF
`Content-Length`; SHA-256 `3EAE03C28FD9D2E8A076EBEB73507E8D4D0F44D90500DECDB0936E0933D1F36A`).
Verified with `data.table::fread` on the selected columns:

- **Rows:** 2,260,701 data rows + 33 footer junk rows (non-numeric
  `id`, e.g. "Total amount funded in policy code 1: …") — drop rows
  whose `id` is not numeric at ingest. All 2,260,668 loan `id`s unique.
  No repeated-header rows.
- **Terms:** only `36 months` (1,609,754) and `60 months` (650,914),
  plus the 33 footer rows.
- **`loan_status` (complete enumeration):** Fully Paid 1,076,751;
  Current 878,317; Charged Off 268,559; Late (31-120 days) 21,467;
  In Grace Period 8,436; Late (16-30 days) 4,349;
  Does not meet the credit policy. Status:Fully Paid 1,988;
  …Status:Charged Off 761; Default 40.
- **Dates:** `issue_d` Jun-2007 → Dec-2018; `last_pymnt_d` max
  Mar-2019; `last_credit_pull_d` max Apr-2019 → snapshot ≈ Apr-2019
  (matches the Kaggle dataset's 2019-04-10 update).
- **Missingness:** tiny except `emp_length` (146,940 ≈ 6.5%);
  `dti` 1,744; `annual_inc` 37 (footer rows); `grade`, `fico_range_low`,
  `purpose`, `loan_amnt`, `int_rate` missing only on footer rows.
- **Fully Paid timing:** `last_pymnt_d − issue_d` vs `term` — median
  payoff is 14 months early (36m loans) / 41 months early (60m);
  on-schedule completion (`diff == term + 1`, first-payment lag)
  is only ~5.4% / ~1.3%. LC "Fully Paid" is mostly early payoff —
  see the matured-vs-prepaid convention in the mapping table.

Still owed at Step 12: by-vintage missingness/coverage checks for the
modelling cohort actually used, the exact `train_cutoff` choice given
the Apr-2019 snapshot, and (only if the Kaggle route is ever used)
byte-identity of the Kaggle `.csv.gz` against this file.

## Step 12 implementation (2026-12-09)

`R/adapt_real.R` + targets `lending_club_file` (tar_file),
`real_params`, `real_latent`, `real_training`, `real_evaluation`.
Dates chosen: snapshot `obs_end` Apr-2019, `train_cutoff` Mar-2016;
train cohorts issued ≤Dec-2014, test cohorts Jan-2015–Mar-2016 (36–50
months grading follow-up, all horizons covered); loans issued after
Mar-2016 excluded at ingest. Kept 1,021,327 loans. Default event
month = `last_pymnt_d` + 4 (120-day charge-off approximation; no
charge-off date column exists). Fully Paid → matured only if payoff
reached the scheduled term (`event_time ≥ term`), else prepaid.
Training-view test cohort is 92.1% calendar-censored (vs 12.2% in the
evaluation view) — the Phase A trap is stronger on real data.

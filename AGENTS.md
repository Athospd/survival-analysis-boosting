# Repo structure: branch-per-analysis

This repo uses a **branch-to-analysis** structure, not a conventional trunk-based one.

- **`main` has nothing working.** It holds only `PLAN.md` (the shared design/hypothesis/build-order doc)
  and this file. Never commit a `_targets.R`, `R/`, or `report/` directory to `main` — there is no
  pipeline here and there is not meant to be one.
- **Each analysis branch is a self-contained, independently runnable project**, with its own `_targets.R`,
  `R/`, `report/*.qmd`, `README.md`, and `docs/`. Two exist so far:
  - `simulated` — Phase A, the simulation study (synthetic data, known ground truth).
  - `lending-club` — Phase B, the real-data study (Lending Club).
  Do not merge these branches into each other or into `main`. If PLAN.md changes in a way that affects
  an analysis branch, port the change there deliberately (don't assume a merge is correct — the branches
  have diverged implementations, e.g. different parametrizations, extra features, fixes).
- **`fix/issue-N-*` branches** are targeted fixes against a specific numbered issue, branched off whichever
  analysis branch (`simulated` or `lending-club`) the issue applies to.
- **`docs/*` branches** hold cross-cutting doc changes (e.g. `docs/rename-branches*`) that may touch
  more than one analysis branch's copy of shared docs.

## Before starting any new design or diagnostic work

1. Run `git fetch origin` and `git branch -a` — there is almost always more already built than `main`
   shows. Check `simulated` and `lending-club` first.
2. Run `gh issue list --state all` before opening a new issue. This project has an active, detailed
   issue history (methodological reviews, bug reports) — a finding that looks novel from `main` alone is
   very likely already filed, and possibly already fixed on a `fix/issue-N-*` branch.
3. Read `docs/methodological_review_*.md` and any `docs/*.md` on the relevant analysis branch before
   writing a new design note — e.g. `docs/risk_directions.md` on `simulated` already documents feature/risk
   directions, hazard log-loadings, and the non-linearity interaction's parametrization in depth.
4. If a diagnostic report, fix, or design note belongs to one analysis, commit it to that analysis's
   branch (or a `fix/issue-N-*` branch off it) — never to `main`, and never as a new standalone branch
   when an existing one already owns that analysis.

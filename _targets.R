library(targets)
library(tarchetypes)

tar_option_set(packages = c("dplyr", "tidyr", "ggplot2", "survival", "broom", "purrr", "GGally"))

list(
  tar_quarto(report_nonlinearity_knob, path = "report/report_nonlinearity_knob.qmd"),
  tar_quarto(report_feature_risk_relationship, path = "report/report_feature_risk_relationship.qmd")
)

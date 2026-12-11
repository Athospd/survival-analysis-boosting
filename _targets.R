library(targets)
library(tarchetypes)

tar_option_set(packages = c("dplyr", "tidyr", "ggplot2", "survival", "broom", "purrr"))

list(
  tar_quarto(report_nonlinearity_knob, path = "report/report_nonlinearity_knob.qmd")
)

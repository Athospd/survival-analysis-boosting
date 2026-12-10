suppressMessages(library(targets))
cat("outdated:", length(tar_outdated()), "\n")
mt <- tar_meta()
for (n in c("fits_gam_binary","fits_logistic","metrics_table")) {
  z <- mt[mt$name == n, ]
  cat(sprintf("%-20s %s\n", n, if (nrow(z)) format(z$time[1]) else "absent"))
}

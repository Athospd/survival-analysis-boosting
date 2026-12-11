# Report provenance (issue #12): resolve the current git commit
# without shelling out. The previous implementation called
# system("git rev-parse HEAD", intern = TRUE) inside tryCatch --
# under tar_quarto rendering the shell call fails (non-zero exit
# raises inside system(intern=TRUE)) and every report silently
# printed "unknown (not a git checkout)". This pure-R walker finds
# the enclosing .git (directory or worktree gitfile), follows HEAD
# -> ref -> commondir loose ref or packed-refs, and returns the
# commit hash. It never errors: failures return "unknown (...)".
git_commit_hash <- function(start = getwd()) {
  dir <- normalizePath(start, mustWork = FALSE)
  repeat {
    dotgit <- file.path(dir, ".git")
    if (file.exists(dotgit)) {
      gitdir <- if (isTRUE(file.info(dotgit)$isdir)) {
        dotgit
      } else {
        line <- tryCatch(readLines(dotgit, warn = FALSE)[1],
                         error = function(e) NA_character_)
        target <- sub("^gitdir:\\s*", "", line)
        if (!grepl("^(/|[A-Za-z]:[/\\\\])", target)) {
          target <- file.path(dir, target)
        }
        normalizePath(target, mustWork = FALSE)
      }
      # Worktrees keep HEAD in their own gitdir but shared refs in
      # the commondir (main .git).
      commondir <- gitdir
      cd_file <- file.path(gitdir, "commondir")
      if (file.exists(cd_file)) {
        cd <- tryCatch(readLines(cd_file, warn = FALSE)[1],
                       error = function(e) NA_character_)
        if (!is.na(cd) && nzchar(cd)) {
          commondir <- if (grepl("^(/|[A-Za-z]:[/\\\\])", cd)) {
            normalizePath(cd, mustWork = FALSE)
          } else {
            normalizePath(file.path(gitdir, cd), mustWork = FALSE)
          }
        }
      }
      head <- tryCatch(readLines(file.path(gitdir, "HEAD"), warn = FALSE)[1],
                       error = function(e) NA_character_)
      if (is.na(head) || !nzchar(head)) return("unknown (no .git/HEAD)")
      if (!grepl("^ref:", head)) return(trimws(head))  # detached HEAD
      ref <- sub("^ref:\\s*", "", head)
      for (base in c(commondir, gitdir)) {
        ref_file <- file.path(base, ref)
        if (file.exists(ref_file)) {
          return(trimws(readLines(ref_file, warn = FALSE)[1]))
        }
      }
      packed <- file.path(commondir, "packed-refs")
      if (file.exists(packed)) {
        hits <- grep(paste0(" ", ref, "$"), readLines(packed, warn = FALSE),
                     value = TRUE)
        if (length(hits) > 0L) {
          return(strsplit(hits[1], "\\s+")[[1]][1])
        }
      }
      return(sprintf("unknown (ref %s not found)", ref))
    }
    parent <- dirname(dir)
    if (identical(parent, dir)) return("unknown (not a git checkout)")
    dir <- parent
  }
}

# ============================================================
# metrics_lib.R
#
# Single source of the metrics and objective functions of the project. Base
# R only (no packages): 05_Metrics.R uses it in every trial (DDS/DE/GA) and in
# the final run with all the outputs, so any change of formula is made here,
# once.
#
# Metrics:
#   kge()      KGE of Gupta et al. (2009, component alpha = ratio of sd) or of
#              Kling et al. (2012, component gamma = ratio of CV). Same result
#              as hydroGOF::KGE(method = "2009"/"2012").
#   kge_inv()  KGE of 1/Q, adding first epsilon = mean(Q_obs)/100 to obs and
#              sim (Pushpalatha et al. 2012), as hydroGOF::KGE(...,
#              fun = function(x) 1/x, epsilon.type = "Pushpalatha2012").
#   esp()      Esp of Dembele et al. (2020): Spearman, ratio of CV and
#              1 - RMSE of the standardized series.
#
# Objective functions (CALIB_OBJECTIVE), with their direction of optimization:
#   Q       KGE09(Q)                                          max  (phase 1)
#   Q_ET    sqrt((1-KGE09(Q))^2 + (1-Esp(ET))^2)              min  (phase 1)
#   E1_Q    (KGE12(Q) + KGE12(1/Q)) / 2   (Garcia et al. 2017) max  (phase 2)
#   E2_QET  sqrt(wQ (1-KGE12(Q))^2 + wET (1-Esp(ET))^2)       min  (phase 2)
#   E3_KGE  KGE12(Q)                                          max  (phase 2)
#   E4_GQET sqrt(wQ (1-E1)^2 + wET (1-Esp(ET))^2), with E1 = (KGE12(Q)+KGE12(1/Q))/2
#                                                             min  (phase 2)
# (E3 and E4 added on 2026-10-17; wQ, wET = OF_W_Q, OF_W_ET, default 0.8/0.2)
# "fitness" is always "higher = better" (OF if max, -OF if min): it is what
# GA maximizes and what DEoptim minimizes with the sign changed. Ostrich
# reads the OF as is from trial_stats.txt and its ostIn.txt sets the sign.
# ============================================================

OBJECTIVES <- list(
  Q      = list(needs_et = FALSE, direction = "max"),
  Q_ET   = list(needs_et = TRUE,  direction = "min"),
  E1_Q    = list(needs_et = FALSE, direction = "max"),
  E2_QET  = list(needs_et = TRUE,  direction = "min"),
  E3_KGE  = list(needs_et = FALSE, direction = "max"),
  E4_GQET = list(needs_et = TRUE,  direction = "min")
)

get_objective_spec <- function(name) {
  spec <- OBJECTIVES[[name]]
  if (is.null(spec)) {
    stop("Unknown CALIB_OBJECTIVE: ", name,
         ". Valid: ", paste(names(OBJECTIVES), collapse = ", "))
  }
  spec
}

# ------------------------------------------------------------
# KGE
# ------------------------------------------------------------

kge <- function(obs, sim, method = c("2012", "2009")) {

  method <- match.arg(method)
  ok <- is.finite(obs) & is.finite(sim)
  obs <- obs[ok]
  sim <- sim[ok]
  n <- length(obs)

  out <- c(kge = NA_real_, r = NA_real_, beta = NA_real_,
           gamma = NA_real_, alpha = NA_real_, n = n)

  if (n < 3) return(out)

  mo <- mean(obs); ms <- mean(sim)
  so <- sd(obs);   ss <- sd(sim)

  if (so == 0 || ss == 0 || mo == 0 || ms == 0) return(out)

  r     <- cor(sim, obs)
  beta  <- ms / mo
  alpha <- ss / so
  gamma <- (ss / ms) / (so / mo)

  var_term <- if (method == "2012") gamma else alpha

  out[c("kge", "r", "beta", "gamma", "alpha")] <-
    c(1 - sqrt((r - 1)^2 + (var_term - 1)^2 + (beta - 1)^2), r, beta, gamma, alpha)
  out
}

kge_inv <- function(obs, sim, method = c("2012", "2009")) {

  method <- match.arg(method)
  ok <- is.finite(obs) & is.finite(sim)
  obs <- obs[ok]
  sim <- sim[ok]

  # Same order as hydroGOF::preproc(): first the valid pairs, then epsilon
  # with the mean of those obs, and only then 1/x.
  eps <- mean(obs) / 100
  out <- kge(1 / (obs + eps), 1 / (sim + eps), method = method)
  c(out, eps = eps)
}

# ------------------------------------------------------------
# Complementary metrics (report; they enter no objective)
# ------------------------------------------------------------

nse <- function(obs, sim) {
  ok <- is.finite(obs) & is.finite(sim)
  obs <- obs[ok]; sim <- sim[ok]
  if (length(obs) < 3 || sd(obs) == 0) return(NA_real_)
  1 - sum((sim - obs)^2) / sum((obs - mean(obs))^2)
}

pbias <- function(obs, sim) {   # %, positive = overestimates
  ok <- is.finite(obs) & is.finite(sim)
  if (sum(ok) < 3 || sum(obs[ok]) == 0) return(NA_real_)
  100 * sum(sim[ok] - obs[ok]) / sum(obs[ok])
}

rmse <- function(obs, sim) {
  ok <- is.finite(obs) & is.finite(sim)
  if (sum(ok) < 3) return(NA_real_)
  sqrt(mean((sim[ok] - obs[ok])^2))
}

# ------------------------------------------------------------
# Esp (Dembele et al. 2020, Eqs. 4-7)
# ------------------------------------------------------------

esp <- function(obs, sim) {

  ok <- is.finite(obs) & is.finite(sim)
  obs <- obs[ok]
  sim <- sim[ok]

  out <- c(esp = NA_real_, r_s = NA_real_, gamma = NA_real_, alpha = NA_real_)

  if (length(obs) < 3) return(out)

  mo <- mean(obs); ms <- mean(sim)
  so <- sd(obs);   ss <- sd(sim)

  if (so == 0 || ss == 0 || mo == 0 || ms == 0) return(out)

  r_s   <- suppressWarnings(cor(obs, sim, method = "spearman"))
  gamma <- (ss / ms) / (so / mo)
  alpha <- 1 - sqrt(mean(((sim - ms) / ss - (obs - mo) / so)^2))

  out[] <- c(1 - sqrt((1 - r_s)^2 + (1 - gamma)^2 + (1 - alpha)^2), r_s, gamma, alpha)
  out
}

# ------------------------------------------------------------
# Objective
# ------------------------------------------------------------

compute_objective <- function(name, m, w_q = 0.8, w_et = 0.2) {

  spec <- get_objective_spec(name)

  of <- switch(
    name,
    Q      = m[["KGE09_Q"]],
    Q_ET   = sqrt((1 - m[["KGE09_Q"]])^2 + (1 - m[["ESP_ET"]])^2),
    E1_Q    = (m[["KGE_Q"]] + m[["KGEinv_Q"]]) / 2,
    E2_QET  = sqrt(w_q * (1 - m[["KGE_Q"]])^2 + w_et * (1 - m[["ESP_ET"]])^2),
    E3_KGE  = m[["KGE_Q"]],
    E4_GQET = sqrt(w_q * (1 - (m[["KGE_Q"]] + m[["KGEinv_Q"]]) / 2)^2 + w_et * (1 - m[["ESP_ET"]])^2)
  )

  of <- as.numeric(of)
  fitness <- if (spec$direction == "max") of else -of

  list(OF = of, direction = spec$direction, fitness = fitness)
}

# ------------------------------------------------------------
# Periods: "a,b" + "c,d" -> mask over dates (union of segments)
# ------------------------------------------------------------

parse_period_segments <- function(starts, ends) {

  s <- as.Date(trimws(strsplit(starts, ",")[[1]]))
  e <- as.Date(trimws(strsplit(ends, ",")[[1]]))

  if (length(s) != length(e) || length(s) == 0 || anyNA(s) || anyNA(e)) {
    stop("Invalid period: start='", starts, "', end='", ends,
         "'. Use dates YYYY-MM-DD, and comma-separated lists of the same length.")
  }
  if (any(e < s)) stop("A segment ends before it starts: ", starts, " / ", ends)

  data.frame(start = s, end = e)
}

in_segments <- function(dates, segments) {
  keep <- rep(FALSE, length(dates))
  for (i in seq_len(nrow(segments))) {
    keep <- keep | (dates >= segments$start[i] & dates <= segments$end[i])
  }
  keep
}

# ------------------------------------------------------------
# Reading of VIC outputs (fluxes_<lat>_<lon>, ASCII with a '#' header)
# ------------------------------------------------------------

read_vic_fluxes <- function(path) {

  hdr <- readLines(path, n = 6)
  cols <- strsplit(trimws(sub("^#", "", hdr[6])), "\\s+")[[1]]

  if (!identical(cols[1:3], c("YEAR", "MONTH", "DAY"))) {
    stop("Unexpected header in ", path, ": ", hdr[6])
  }

  x <- scan(path, skip = 6, quiet = TRUE)

  if (length(x) %% length(cols) != 0) {
    stop("fluxes file truncated or with inconsistent columns: ", path)
  }

  m <- matrix(x, ncol = length(cols), byrow = TRUE)
  colnames(m) <- cols
  as.data.frame(m)
}

flux_key_from_name <- function(file_names) {
  x <- sub("\\.gz$", "", sub("^fluxes_", "", basename(file_names)))
  lat <- suppressWarnings(as.numeric(sub("_.*$", "", x)))
  lon <- suppressWarnings(as.numeric(sub("^[^_]*_", "", x)))
  paste0(round(lat, 5), "_", round(lon, 5))
}

# ------------------------------------------------------------
# ET: MOD16 8-day windows (date, min(date+7, 31-Dec)) over daily ET
# ------------------------------------------------------------

et_window_sums <- function(dates, et_daily, window_starts) {

  full_dates <- seq(min(dates), max(dates), by = "day")
  v <- rep(0, length(full_dates))
  v[match(dates, full_dates)] <- et_daily
  cum <- cumsum(v)

  yr_end <- as.Date(paste0(format(window_starts, "%Y"), "-12-31"))
  window_end <- pmin(window_starts + 7, yr_end)

  idx_end  <- match(window_end, full_dates)
  idx_prev <- match(window_starts, full_dates) - 1L

  end_val   <- ifelse(is.na(idx_end), NA_real_, cum[idx_end])
  start_val <- ifelse(is.na(idx_prev) | idx_prev < 1, 0, cum[pmax(idx_prev, 1L)])
  start_val[is.na(idx_prev)] <- NA_real_

  end_val - start_val
}

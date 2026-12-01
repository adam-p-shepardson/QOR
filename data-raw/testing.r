# Metadata ----
# Authors: Adam Shepardson
# Contact: apshepardson@albany.edu
# Date Last Edited: 11/30/2026
# Purpose: Test QOR package functions

# Path
#local_path <- "~/GitHub/Academic/QOR/" # Linux path
local_path <- "/Users/adamshep/Documents/GitHub/QOR/" # Mac path
library(tidyverse)

# Download necessary files for testing (too big to store on GitHub)
source(paste0(local_path, "data-raw/download_data.r"))

# Re-compile package and load QOR
devtools::document(local_path)
pkgdown::build_reference(local_path)
devtools::load_all(local_path)
    
# Re-compile github website (local testing)
pkgdown::clean_site(local_path)
pandoc::pandoc_activate()
#rmarkdown::pandoc_exec() %>% dirname()
#usethis::edit_r_environ() # only needed once
pkgdown::build_site(local_path)

# Push website to GitHub
usethis::use_pkgdown_github_pages()

# Load testing data
test <- haven::read_dta(system.file("example_data", "sample_2022_addresses.dta", package = "QOR"))

# Load shapefiles
state_shape <- sf::read_sf(dsn = paste0(local_path, "data-raw/Extracted/North_Carolina_State_Boundary")) %>%
    dplyr::summarize(geometry = sf::st_union(geometry)) # made up of separate counties by default
zip_shape <- sf::read_sf(dsn = paste0(local_path, "data-raw/Extracted/ZIP_2022"))
district_shape <- sf::read_sf(dsn = paste0(local_path, "data-raw/Extracted/SCHOOL_SY2022"))

small_test <- test %>%
    dplyr::slice_sample(n = 5000) # take a small random sample of 5,000 addresses for testing

# Query test
test_query <- query(
  units = small_test,
  unit_id = "statevoterid",
  street = "street",
  city = "city",
  state = "state",
  state_shape = state_shape,
  units_per_batch = 1000,
  method = "census",
  sleep_time = 2,
  year = 2025,
  unit_zip = "postalcode",
  max_tries = 15
)

matched <- test_query[[1]]
unmatched <- test_query[[2]]
overlap <- dplyr::filter(matched, statevoterid %in% unmatched$statevoterid)

# Overlay test
test_overlay <- overlay(
  points = matched,
  polygons = district_shape,
  point_id = "statevoterid",
  polygon_id = "GEOID",
  used_NCES = TRUE,
  FIPS_code = "37",
  FIPS_col = "STATEFP"
)

dist_matched <- dplyr::filter(test_overlay, !is.na(distance))

# Recover test
test_recover <- recover(
  units = unmatched,
  polygons = district_shape,
  zipcodes = zip_shape,
  unit_id = "statevoterid",
  unit_zip = "postalcode",
  polygon_id = "GEOID",
  zip_id = "ZCTA5CE20",
  state_shape = state_shape,
  used_NCES = TRUE,
  FIPS_code = "37",
  FIPS_col = "STATEFP"
)

recovered <- test_recover[[1]]
no_match <- test_recover[[2]]

print(nrow(recovered) + nrow(no_match) + nrow(test_overlay) == nrow(small_test)) # check that all addresses are accounted for in the final output
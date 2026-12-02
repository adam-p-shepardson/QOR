#' Recover Failed Point-to-Polygon Matches Using Zipcodes
#'
#' The `recover()` function performs the "Recover" (Step 3) operation from the QOR Method.
#'
#' This function:
#' - Assigns units (e.g., voters) to polygon geometries (e.g., school districts) using zipcodes as a spatial crosswalk.
#' - Requires that all units, polygons, and zipcodes each have a unique identifier column.
#' - If observations are not unique (e.g., panel data), use only one timepoint per function call (e.g., all voters in one year, then all voters from the next year, etc.).
#' - Returns a match that assigns **one** polygon to each unit: the polygon whose internal point is closest to the centroid of that unit's zipcode. The function also returns units that could not be matched to a zipcode as a second table.
#' - Intended for cases where the "Query" operation fails to convert an address to a point geometry.
#' - To return multiple polygons per unit, you will need to modify the code.
#'
#' @param units Dataframe or tibble containing unit information (must have unique unit_id and a zipcode variable).
#' @param polygons sf object containing polygon geometries (e.g., school districts).
#' @param zipcodes sf object containing zipcode tabulation area geometries (ZCTAs).
#' @param unit_id Name of the column in the units dataframe that contains unique identifiers for each unit (default: "unit_id"). Preferably as string.
#' @param unit_zip Name of the column in the units dataframe that contains the zipcodes (default: "postalcode"). Preferably as string. NOTE: users strongly recommended to first compare unit_zip's formatting to the zip_id column in the zipcodes object.
#' @param polygon_id Name of the column in the polygons sf object that contains unique identifiers for each polygon (default: "polygon_id"). Preferably as string.
#' @param zip_id Name of the column in the zipcodes sf object that contains unique identifiers for each zipcode (default: "postalcode"). Preferably as string.
#' @param state_shape sf object containing the shape of the state (used to filter zipcodes to the state).
#' @param used_NCES Boolean indicating whether the user input NCES school district shapefiles or other shapefiles with a state FIPS_code as the polygons (default: FALSE).
#' @param FIPS_code State FIPS code in two-digit character form (e.g., '09', '10',  etc...) to filter NCES school district shapefiles (default: NULL, which means no filtering by state). NOTE: If FIPS_code indicates a New England state, the Recover function will automatically pad short strings with extra left zeros (e.g., 1201 --> 01201)
#' @param FIPS_col Column name in your polygons dataset containing FIPS_code. Preferably should be a character/string variable (default: NULL, which means no filtering by state).
#'
#' @return A list with two items: (1) Tibble with five columns: unit_id (string), polygon_id (string), postalcode (string), distance (numeric, meters), and a binary flag for matched_byzip, where each unit_id is matched to one polygon_id. (2) Tibble for units that could not be matched to a zipcode (i.e., no recovery possible) with columns for unit_id and postalcode.
#'
#' @importFrom dplyr filter mutate tibble rename_with slice_min select
#' @importFrom magrittr %>%
#' @importFrom tidyr pivot_longer
#' @importFrom tictoc tic.clearlog tic toc
#' @importFrom sf st_make_valid st_transform st_point_on_surface st_crs st_filter st_centroid st_distance
#' @importFrom tibble rownames_to_column
#' @importFrom stringr str_trim str_sub str_pad
#' @export
recover <- function(units = NULL, polygons = NULL, zipcodes = NULL, unit_id = "unit_id", unit_zip = "postalcode", 
    polygon_id = "polygon_id", zip_id = "postalcode", state_shape = NULL, used_NCES = FALSE, FIPS_code = NULL, FIPS_col = NULL) {
  
    tictoc::tic.clearlog() # clear time log as safety check
    tictoc::tic("Runtime: Recover Full Time") # Start timer for the entire recover process

    # Check that the inputs are valid
    if (!is.data.frame(units)) {
        stop("Units must be a data.frame or tibble object.")
    } else if (is.null(units) || is.null(polygons) || is.null(zipcodes) || is.null(state_shape) || nrow(units) == 0 || nrow(polygons) == 0 || nrow(zipcodes) == 0) {
        stop("The units dataset, polygons shapefile, zipcodes shapefile, and a state shapefile must all be provided.")
    } else if (!inherits(polygons, "sf") || !inherits(zipcodes, "sf")) {
        stop("Polygons and zipcodes must be sf objects (convert to sf format using functions from sf package).")
    } else if (!unit_id %in% names(units) || !unit_zip %in% names(units)) {
        stop(paste("The unit_id ('", unit_id, "') or unit_zip ('", unit_zip, "') is not found in the units dataset.", sep = ""))
    } else if (!polygon_id %in% names(polygons)) {
        stop(paste("The polygon_id ('", polygon_id, "') is not found in the polygons dataset.", sep = ""))
    } else if (!zip_id %in% names(zipcodes)) {
        stop(paste("The zip_id ('", zip_id, "') is not found in the zipcodes dataset.", sep = ""))
    } else if (!inherits(state_shape, "sf")) {
        stop("State shape must be an sf object (convert to sf format using functions from sf package).")
    } else if (length((unique(units[[unit_id]]))) != length(units[[unit_id]])) {
        stop(paste("The unit_id ('", unit_id, "') does not uniquely identify each row in the units dataset.", sep = ""))
    } else if (length((unique(polygons[[polygon_id]]))) != length(polygons[[polygon_id]])) {
        stop(paste("The polygon_id ('", polygon_id, "') does not uniquely identify each row in the polygons dataset.", sep = ""))
    } else if (length((unique(zipcodes[[zip_id]]))) != length(zipcodes[[zip_id]])) {
        stop(paste("The zip_id ('", zip_id, "') does not uniquely identify each row in the zipcodes dataset.", sep = ""))
    } else if (!is.null(FIPS_code) && is.null(FIPS_col)) {
        stop("If you provide a value for FIPS_code, you must also provide the name of the column containing state FIPS codes in your polygons dataset (FIPS_col).")
    } else if (!is.null(FIPS_code) && (!is.character(FIPS_code) || nchar(FIPS_code) != 2)) {
        stop("FIPS_code must be a two-digit character string (e.g., '09', '37').")
    } else if (is.null(FIPS_code) && !is.null(FIPS_col)) {
        stop("If you provide a value for FIPS_col, you must also provide a value for FIPS_code to filter your polygons dataset by state.")
    } else if (!is.null(FIPS_col) && !FIPS_col %in% names(polygons)) {
        stop(paste("The FIPS_col ('", FIPS_col, "') provided was not found in the polygons dataset.", sep = ""))
    } else { # Can proceed after equalizing crs
        # Clean up geometries
        polygons <- polygons %>%
        sf::st_make_valid() %>%
        sf::st_transform(., crs = sf::st_crs(zipcodes))  # sets the objects to the same coordinate reference system.
        state_shape <- state_shape %>%
        sf::st_make_valid() %>% 
        sf::st_transform(., crs = sf::st_crs(zipcodes))
        zipcodes <- zipcodes %>%
        sf::st_make_valid() %>%
        sf::st_filter(., state_shape) # filters zipcodes to the state shape

        # Convert custom names to standard names
        colnames(units)[colnames(units) == unit_id] <- "unit_id" 
        if (!is.character(units$unit_id)) {
          units$unit_id <- as.character(units$unit_id)
        }
        colnames(units)[colnames(units) == unit_zip] <- "postalcode"
        if(!is.character(units$postalcode)) {
            units$postalcode <- as.character(units$postalcode)
        }
        colnames(polygons)[colnames(polygons) == polygon_id] <- "polygon_id"
        if (!is.character(polygons$polygon_id)) {
          polygons$polygon_id <- as.character(polygons$polygon_id)
        }
        colnames(zipcodes)[colnames(zipcodes) == zip_id] <- "postalcode"
        if (!is.character(zipcodes$postalcode)) {
          zipcodes$postalcode <- as.character(zipcodes$postalcode)
        }
        if (!is.null(FIPS_col)) {
          colnames(polygons)[colnames(polygons) == FIPS_col] <- "state_fips"
          if (!is.character(polygons$state_fips)) {
            polygons$state_fips <- as.character(polygons$state_fips)
          }
        }

        # If NCES shapefiles but user is not filtering, inform about ability to filter polygons to the state FIPS code
        if (used_NCES == TRUE && (is.null(FIPS_code) || is.null(FIPS_col))) {
          warning(paste(
          "Raw NCES school district shapefiles are national and we can use a State FIPS code to filter them (massively reduce compute time).\nWe strongly suggest providing a value for FIPS_code (e.g., '37' for North Carolina)."
          ))
        } 

        # Filter down to state FIPS code if user is providing FIPS
        if (!is.null(FIPS_code) && !is.null(FIPS_col)) {
          polygons <- polygons %>%
            dplyr::filter(., .data$state_fips == as.character(FIPS_code))

          if(nrow(polygons) == 0) {
            stop(paste("No polygons found for the provided FIPS_code ('", FIPS_code, "'). Please check your FIPS_code and FIPS_col inputs.", sep = ""))
          }
        } 
    }
  
  # Remove any zips with missing ID's
  zipcodes <- zipcodes %>%
    dplyr::filter(!is.na(.data$postalcode) & .data$postalcode != "")

  # Find zip centroids
  statezips_center <- sf::st_centroid(zipcodes)

  # Find internal points of polygons
  statedistricts_internal <- sf::st_point_on_surface(polygons)
  
  # Find the distances between every zip centroid and every district internal point
  tictoc::tic("Runtime: School District Distances to Zips")
  statedistances <- sf::st_distance(statezips_center, statedistricts_internal)
  
  # Create dataset of distances between centroids and internal points
  statedistances <- matrix(as.numeric(statedistances), nrow = nrow(statedistances), ncol = ncol(statedistances),
                            dimnames = list(statezips_center$postalcode, statedistricts_internal$polygon_id))
  statedistances <- as.data.frame(statedistances, check.names = FALSE)
  
  # Tidy the distances dataset
  statedistances <- tibble::rownames_to_column(statedistances, "postalcode") %>%
    tidyr::pivot_longer(cols = !postalcode, names_to = "polygon_id", values_to = "distance") 
  statedistances$distance <- as.numeric(statedistances$distance) 
  
  tictoc::toc(log = TRUE) # store distances time
  
  # Store all units to be recovered
  all_ids <- unique(units$unit_id)
  
  # Instantiate dataset for storing final matches
  unmatchedset <- dplyr::tibble(unit_id = all_ids, postalcode = NA, polygon_id = NA, distance = NA, matched_byzip = 1)
  
  tictoc::tic("Runtime: Recovery Loop")
  id_count <- 0
  missing_count <- 0
  
  ## Assign the recovered units to the closest polygon to zip centroid (based on internal point)
  no_zip <- tibble()
  paddable <- c("09", "23", "25", "33", "34", "36", "44", "50") # states that can have zero-pad zip codes (New England)
  for(uid in all_ids) {
    id_count <- id_count + 1
      if (id_count %% 1000 == 0) { # progress update every 1000 ids
        message(paste0("Now attempting to assign a polygon (based on zipcode) to unit ", as.character(id_count), " out of the ", as.character(length(all_ids)), " units who could not be geocoded"))
      }

    # Get the unit's postalcode
    temp <- units %>% 
      filter(., .data$unit_id == uid)
    my_zip <- stringr::str_trim(temp$postalcode[1], side = "both")
    # Try to accomodate zips with leading zeros that users may have convered to numeric (wrongly)
    if (!is.null(FIPS_code) && as.character(FIPS_code) %in% paddable && !is.na(my_zip) && nchar(my_zip) > 0 && nchar(my_zip) < 5) {
        my_zip <- stringr::str_pad(my_zip, width = 5, side = "left", pad = "0")
    }
    # Treat NA, empty string, or short strings as missing
    if (is.na(my_zip) || my_zip == "" || nchar(my_zip) < 5) {
      # Route to no_zip, as no usable zipcode to match against
      temp2 <- unmatchedset %>% dplyr::filter(., .data$unit_id == uid) %>% dplyr::select(., -c(matched_byzip, polygon_id, distance))
      no_zip <- dplyr::bind_rows(no_zip, temp2)
      no_zip$postalcode[no_zip$unit_id == uid] <- my_zip  # preserves NA/empty/short value for diagnostics
      unmatchedset <- unmatchedset %>% dplyr::filter(., .data$unit_id != uid)
      missing_count <- missing_count + 1
      rm(temp2)
      next  # skip the rest of this iteration
    }
    if(nchar(my_zip) > 5) {
      # To account for hyphenated zipcodes, just use first 5 digits
      my_zip <- stringr::str_sub(my_zip, 1, 5)
    }
    # Filter statedistances dataset to just that zip; extract closest polygon_id
    data <- statedistances %>% dplyr::filter(., .data$postalcode == my_zip) %>% dplyr::slice_min(distance, n = 1, with_ties = FALSE)
    # Follow-through on binding to unmatchedset only if zipcode was actually in statedistances (i.e., in the state based on Census ZCTAs)
    if(length(unique(data$postalcode)) == 1) {
      # Extract information to correct row in unmatchedset
      unmatchedset$polygon_id[unmatchedset$unit_id == uid] <- data$polygon_id
      unmatchedset$distance[unmatchedset$unit_id == uid] <- data$distance
      unmatchedset$postalcode[unmatchedset$unit_id == uid] <- data$postalcode
      rm(data)
    } else if(length(unique(data$postalcode)) != 1) {
      # store units with no zip match in separate dataset to return/inspect 
      temp2 <- unmatchedset %>% dplyr::filter(., .data$unit_id == uid) %>% dplyr::select(., -c(matched_byzip, polygon_id, distance))
      no_zip <- dplyr::bind_rows(no_zip, temp2) 
      no_zip$postalcode[no_zip$unit_id == uid] <- my_zip
      # Remove from unmatchedset if no match possible (zip not in census shapefile for the state)
      unmatchedset <- unmatchedset %>% dplyr::filter(., .data$unit_id != uid) 
      missing_count <- missing_count + 1
      rm(temp2)
    }
  }
  
  rm(statedistances) # free up more RAM immediately
  gc() # garbage collection
  tictoc::toc(log = TRUE) # store recovery loop time

  ## Return the unmatchedset with unit_id, polygon_id, distance, flag for matched_byzip, and postalcode
  # Recover user's original unit_id and polygon_id names
  colnames(unmatchedset)[colnames(unmatchedset) == "unit_id"] <- unit_id
  colnames(unmatchedset)[colnames(unmatchedset) == "polygon_id"] <- polygon_id
  colnames(unmatchedset)[colnames(unmatchedset) == "postalcode"] <- unit_zip
  colnames(no_zip)[colnames(no_zip) == "unit_id"] <- unit_id
  colnames(no_zip)[colnames(no_zip) == "postalcode"] <- unit_zip
  # label flag for matched_byzip
  attr(unmatchedset$matched_byzip, "label") <- "unit_id matched to polygon_id by zipcode (1 = yes)"
  
  # Return the unmatchedset
  tictoc::toc(log = TRUE) # print full time
  message(paste0("Note: Could not recover a match for ", as.character(missing_count), " units because their zipcodes were not found in state's Census zipcodes."))

  # Return final list object
  return(list(zip_matched = unmatchedset, no_zip = no_zip))

}

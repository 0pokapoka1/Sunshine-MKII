# Convert Sunshine's CalVer into the three numeric fields accepted by Windows Installer.
#
# CalVer releases use YYYY.MMDD.HHMMSS. Windows Installer ProductVersion accepts
# major <= 255, minor <= 255, and build <= 65535. Encode the timestamp into a
# 32-bit value and split it across those fields. Numeric tuple ordering is then
# identical to chronological ordering, with one-second resolution.
#
# The year calculation reserves 366 days for every year. This keeps the mapping
# monotonic across leap and non-leap year boundaries without platform date APIs.
# The supported range starts in 2000 and is bounded by the MSI major field.

# Convert a Gregorian date into the monotonic day index used by the MSI mapping.
function(sunshine_get_calver_day_index year month day out_valid out_day_index)
    set(valid FALSE)
    set(day_index "")

    if(year LESS 2000 OR month LESS 1 OR month GREATER 12)
        set(${out_valid} FALSE PARENT_SCOPE)
        set(${out_day_index} "" PARENT_SCOPE)
        return()
    endif()

    math(EXPR mod_400 "${year}%400")
    math(EXPR mod_100 "${year}%100")
    math(EXPR mod_4 "${year}%4")
    set(leap_year FALSE)
    if(mod_400 EQUAL 0)
        set(leap_year TRUE)
    elseif(mod_4 EQUAL 0 AND NOT mod_100 EQUAL 0)
        set(leap_year TRUE)
    endif()

    set(month_lengths 31 28 31 30 31 30 31 31 30 31 30 31)
    math(EXPR month_index "${month}-1")
    list(GET month_lengths ${month_index} days_in_month)
    if(month EQUAL 2 AND leap_year)
        set(days_in_month 29)
    endif()
    if(day LESS 1 OR day GREATER days_in_month)
        set(${out_valid} FALSE PARENT_SCOPE)
        set(${out_day_index} "" PARENT_SCOPE)
        return()
    endif()

    set(day_of_year 0)
    set(month_number 1)
    foreach(days IN LISTS month_lengths)
        if(month_number LESS month)
            math(EXPR day_of_year "${day_of_year}+${days}")
        endif()
        math(EXPR month_number "${month_number}+1")
    endforeach()
    if(month GREATER 2 AND leap_year)
        math(EXPR day_of_year "${day_of_year}+1")
    endif()
    math(EXPR day_of_year "${day_of_year}+${day}-1")
    math(EXPR day_index "(${year}-2000)*366+${day_of_year}")

    set(valid TRUE)
    set(${out_valid} "${valid}" PARENT_SCOPE)
    set(${out_day_index} "${day_index}" PARENT_SCOPE)
endfunction()

# Convert the compact HHMMSS value from release_setup into seconds since midnight.
function(sunshine_get_calver_time_seconds input_time out_valid out_seconds)
    set(valid FALSE)
    set(seconds "")

    string(LENGTH "${input_time}" time_length)
    if(time_length GREATER 6)
        set(${out_valid} FALSE PARENT_SCOPE)
        set(${out_seconds} "" PARENT_SCOPE)
        return()
    endif()
    while(time_length LESS 6)
        string(PREPEND input_time "0")
        math(EXPR time_length "${time_length}+1")
    endwhile()

    string(SUBSTRING "${input_time}" 0 2 hour)
    string(SUBSTRING "${input_time}" 2 2 minute)
    string(SUBSTRING "${input_time}" 4 2 second)
    if(hour GREATER 23 OR minute GREATER 59 OR second GREATER 59)
        set(${out_valid} FALSE PARENT_SCOPE)
        set(${out_seconds} "" PARENT_SCOPE)
        return()
    endif()

    math(EXPR seconds "${hour}*3600+${minute}*60+${second}")
    set(valid TRUE)
    set(${out_valid} "${valid}" PARENT_SCOPE)
    set(${out_seconds} "${seconds}" PARENT_SCOPE)
endfunction()

# Parse YYYY.MMDD.HHMMSS and return its monotonic second index.
function(sunshine_get_calver_timestamp input out_valid out_timestamp)
    set(valid FALSE)
    set(timestamp "")

    if(NOT "${input}" MATCHES "^([0-9][0-9][0-9][0-9])\\.([0-9]+)\\.([0-9]+)([-+].*)?$")
        set(${out_valid} FALSE PARENT_SCOPE)
        set(${out_timestamp} "" PARENT_SCOPE)
        return()
    endif()
    set(year "${CMAKE_MATCH_1}")
    set(month_day "${CMAKE_MATCH_2}")
    set(input_time "${CMAKE_MATCH_3}")

    string(LENGTH "${month_day}" date_length)
    if(date_length EQUAL 3)
        string(SUBSTRING "${month_day}" 0 1 month)
        string(SUBSTRING "${month_day}" 1 2 day)
    elseif(date_length EQUAL 4)
        string(SUBSTRING "${month_day}" 0 2 month)
        string(SUBSTRING "${month_day}" 2 2 day)
    else()
        set(${out_valid} FALSE PARENT_SCOPE)
        set(${out_timestamp} "" PARENT_SCOPE)
        return()
    endif()

    sunshine_get_calver_day_index("${year}" "${month}" "${day}" date_valid day_index)
    sunshine_get_calver_time_seconds("${input_time}" time_valid seconds_of_day)
    if(NOT date_valid OR NOT time_valid)
        set(${out_valid} FALSE PARENT_SCOPE)
        set(${out_timestamp} "" PARENT_SCOPE)
        return()
    endif()

    math(EXPR timestamp "${day_index}*86400+${seconds_of_day}")
    set(valid TRUE)
    set(${out_valid} "${valid}" PARENT_SCOPE)
    set(${out_timestamp} "${timestamp}" PARENT_SCOPE)
endfunction()

# Return a valid three-field MSI ProductVersion, preserving already-valid PR versions.
function(sunshine_get_msi_product_version input out_valid out_version)
    set(valid FALSE)
    set(version "")

    sunshine_get_calver_timestamp("${input}" calver_valid timestamp)
    if(calver_valid)
        math(EXPR major "${timestamp}/16777216")
        math(EXPR minor "(${timestamp}/65536)%256")
        math(EXPR build "${timestamp}%65536")
        if(major LESS_EQUAL 255)
            set(version "${major}.${minor}.${build}")
            set(valid TRUE)
        endif()
    elseif("${input}" MATCHES "^([0-9]+)\\.([0-9]+)\\.([0-9]+)([-+].*)?$")
        set(major "${CMAKE_MATCH_1}")
        set(minor "${CMAKE_MATCH_2}")
        set(build "${CMAKE_MATCH_3}")
        if(major LESS_EQUAL 255 AND minor LESS_EQUAL 255 AND build LESS_EQUAL 65535)
            set(version "${major}.${minor}.${build}")
            set(valid TRUE)
        endif()
    endif()

    set(${out_valid} "${valid}" PARENT_SCOPE)
    set(${out_version} "${version}" PARENT_SCOPE)
endfunction()

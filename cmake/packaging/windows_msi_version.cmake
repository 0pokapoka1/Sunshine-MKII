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
function(sunshine_get_msi_product_version input out_valid out_version)
    set(_valid FALSE)
    set(_version "")

    # CalVer from release_setup: YYYY.MMDD.HHMMSS (leading zeroes are removed
    # from the month and time integers, so the fields must be reconstructed).
    if("${input}" MATCHES "^([0-9][0-9][0-9][0-9])\\.([0-9]+)\\.([0-9]+)([-+].*)?$")
        set(_year "${CMAKE_MATCH_1}")
        set(_month_day "${CMAKE_MATCH_2}")
        set(_time "${CMAKE_MATCH_3}")

        string(LENGTH "${_month_day}" _date_length)
        if(_date_length EQUAL 3)
            string(SUBSTRING "${_month_day}" 0 1 _month)
            string(SUBSTRING "${_month_day}" 1 2 _day)
        elseif(_date_length EQUAL 4)
            string(SUBSTRING "${_month_day}" 0 2 _month)
            string(SUBSTRING "${_month_day}" 2 2 _day)
        else()
            set(${out_valid} FALSE PARENT_SCOPE)
            set(${out_version} "" PARENT_SCOPE)
            return()
        endif()

        string(LENGTH "${_time}" _time_length)
        if(_time_length GREATER 6)
            set(${out_valid} FALSE PARENT_SCOPE)
            set(${out_version} "" PARENT_SCOPE)
            return()
        endif()
        while(_time_length LESS 6)
            string(PREPEND _time "0")
            math(EXPR _time_length "${_time_length}+1")
        endwhile()

        string(SUBSTRING "${_time}" 0 2 _hour)
        string(SUBSTRING "${_time}" 2 2 _minute)
        string(SUBSTRING "${_time}" 4 2 _second)

        if(_year LESS 2000 OR _month LESS 1 OR _month GREATER 12 OR
           _hour GREATER 23 OR _minute GREATER 59 OR _second GREATER 59)
            set(${out_valid} FALSE PARENT_SCOPE)
            set(${out_version} "" PARENT_SCOPE)
            return()
        endif()

        # Gregorian leap-year rule.
        math(EXPR _mod_400 "${_year}%400")
        math(EXPR _mod_100 "${_year}%100")
        math(EXPR _mod_4 "${_year}%4")
        set(_leap_year FALSE)
        if(_mod_400 EQUAL 0)
            set(_leap_year TRUE)
        elseif(_mod_4 EQUAL 0 AND NOT _mod_100 EQUAL 0)
            set(_leap_year TRUE)
        endif()

        set(_month_lengths 31 28 31 30 31 30 31 31 30 31 30 31)
        math(EXPR _month_index "${_month}-1")
        list(GET _month_lengths ${_month_index} _days_in_month)
        if(_month EQUAL 2 AND _leap_year)
            set(_days_in_month 29)
        endif()
        if(_day LESS 1 OR _day GREATER _days_in_month)
            set(${out_valid} FALSE PARENT_SCOPE)
            set(${out_version} "" PARENT_SCOPE)
            return()
        endif()

        set(_day_of_year 0)
        set(_month_number 1)
        foreach(_days IN LISTS _month_lengths)
            if(_month_number LESS _month)
                math(EXPR _day_of_year "${_day_of_year}+${_days}")
            endif()
            math(EXPR _month_number "${_month_number}+1")
        endforeach()
        if(_month GREATER 2 AND _leap_year)
            math(EXPR _day_of_year "${_day_of_year}+1")
        endif()
        math(EXPR _day_of_year "${_day_of_year}+${_day}-1")

        math(EXPR _day_index "(${_year}-2000)*366+${_day_of_year}")
        math(EXPR _seconds "${_day_index}*86400+${_hour}*3600+${_minute}*60+${_second}")
        math(EXPR _major "${_seconds}/16777216")
        math(EXPR _minor "(${_seconds}/65536)%256")
        math(EXPR _build "${_seconds}%65536")

        if(_major GREATER 255)
            set(${out_valid} FALSE PARENT_SCOPE)
            set(${out_version} "" PARENT_SCOPE)
            return()
        endif()

        set(_version "${_major}.${_minor}.${_build}")
        set(_valid TRUE)
    elseif("${input}" MATCHES "^([0-9]+)\\.([0-9]+)\\.([0-9]+)([-+].*)?$")
        # Keep PR/local numeric versions intact when they already fit MSI.
        set(_major "${CMAKE_MATCH_1}")
        set(_minor "${CMAKE_MATCH_2}")
        set(_build "${CMAKE_MATCH_3}")
        if(_major LESS_EQUAL 255 AND _minor LESS_EQUAL 255 AND _build LESS_EQUAL 65535)
            set(_version "${_major}.${_minor}.${_build}")
            set(_valid TRUE)
        endif()
    endif()

    set(${out_valid} "${_valid}" PARENT_SCOPE)
    set(${out_version} "${_version}" PARENT_SCOPE)
endfunction()

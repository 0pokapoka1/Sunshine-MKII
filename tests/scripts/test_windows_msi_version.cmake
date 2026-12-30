include("${CMAKE_CURRENT_LIST_DIR}/../../cmake/packaging/windows_msi_version.cmake")

# Assert that a version maps to the expected MSI ProductVersion.
function(assert_version input expected)
    sunshine_get_msi_product_version("${input}" valid actual)
    if(NOT valid OR NOT actual STREQUAL expected)
        message(FATAL_ERROR "Expected '${input}' -> '${expected}', got valid='${valid}', version='${actual}'")
    endif()
endfunction()

# Assert that an unsupported version is rejected.
function(assert_invalid input)
    sunshine_get_msi_product_version("${input}" valid actual)
    if(valid)
        message(FATAL_ERROR "Expected '${input}' to be rejected, got '${actual}'")
    endif()
endfunction()

assert_version("2026.914.233613" "50.84.19949")
assert_version("2026.914.233614" "50.84.19950")
assert_version("2026.101.1" "49.1.33281")
assert_version("2024.229.0" "45.138.16512")
assert_version("2024.301.0" "45.139.37376")
assert_version("0.0.2" "0.0.2")
assert_version("0.0.65535" "0.0.65535")
assert_version("0.0.0-local" "0.0.0")

assert_invalid("2025.229.0")
assert_invalid("2026.1332.0")
assert_invalid("2026.231.0")
assert_invalid("2026.914.240000")
assert_invalid("2026.914.1234567")
assert_invalid("0.0.65536")
assert_invalid("2136.101.0")

sunshine_get_msi_product_version("2025.1231.235959" validbefore_version before_version)
sunshine_get_msi_product_version("2026.101.0" validafter_version after_version)
if(NOT validbefore_version OR NOT validafter_version OR NOT before_version VERSION_LESS after_version)
    message(FATAL_ERROR
        "MSI versions are not monotonic across the year boundary: "
        "'${before_version}' -> '${after_version}'"
    )
endif()

sunshine_get_msi_product_version("2026.914.233613" validcurrent_version current_version)
sunshine_get_msi_product_version("2026.914.233614" validnext_version next_version)
if(NOT validcurrent_version OR NOT validnext_version OR NOT current_version VERSION_LESS next_version)
    message(FATAL_ERROR
        "MSI versions are not monotonic at one-second resolution: "
        "'${current_version}' -> '${next_version}'"
    )
endif()

message(STATUS "Windows MSI ProductVersion mapping tests passed.")

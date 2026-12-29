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

sunshine_get_msi_product_version("2025.1231.235959" _valid_before _before)
sunshine_get_msi_product_version("2026.101.0" _valid_after _after)
if(NOT _valid_before OR NOT _valid_after OR NOT _before VERSION_LESS _after)
    message(FATAL_ERROR "MSI versions are not monotonic across the year boundary: '${_before}' -> '${_after}'")
endif()

sunshine_get_msi_product_version("2026.914.233613" _valid_current _current)
sunshine_get_msi_product_version("2026.914.233614" _valid_next _next)
if(NOT _valid_current OR NOT _valid_next OR NOT _current VERSION_LESS _next)
    message(FATAL_ERROR "MSI versions are not monotonic at one-second resolution: '${_current}' -> '${_next}'")
endif()

message(STATUS "Windows MSI ProductVersion mapping tests passed.")

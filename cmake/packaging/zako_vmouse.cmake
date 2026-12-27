# Fetch and package the signed Zako Virtual Mouse driver for Windows AMD64.
# Driver binaries are downloaded unchanged and verified against pinned SHA-256 hashes.
set(ZAKO_VMOUSE_VERSION "v1.3.2")
set(ZAKO_VMOUSE_REPO "AlkaidLab/zako-vmouse-release")
set(ZAKO_VMOUSE_DIR "${CMAKE_BINARY_DIR}/_zako_vmouse")
set(NEFCON_VERSION "v1.18.74")
set(NEFCON_ZIP "${CMAKE_BINARY_DIR}/_nefcon_${NEFCON_VERSION}.zip")
set(NEFCON_DIR "${CMAKE_BINARY_DIR}/_nefcon")
set(NEFCON_EXE "${NEFCON_DIR}/nefconw.exe")
file(MAKE_DIRECTORY "${ZAKO_VMOUSE_DIR}" "${NEFCON_DIR}")

# sunshine_download_verified: Download a pinned asset, verify SHA-256, and retry transient failures.
function(sunshine_download_verified url destination sha256)
    if(EXISTS "${destination}")
        file(SHA256 "${destination}" cached_hash)
        if(cached_hash STREQUAL "${sha256}")
            return()
        endif()
        file(REMOVE "${destination}")
    endif()

    set(attempt 0)
    while(attempt LESS 3)
        math(EXPR attempt "${attempt} + 1")
        file(DOWNLOAD "${url}" "${destination}" STATUS download_status
             EXPECTED_HASH "SHA256=${sha256}" TLS_VERIFY ON
             TIMEOUT 90 INACTIVITY_TIMEOUT 15)
        list(GET download_status 0 download_code)
        if(download_code EQUAL 0)
            return()
        endif()

        list(GET download_status 1 download_message)
        file(REMOVE "${destination}")
        if(attempt LESS 3)
            message(WARNING "Verified download attempt ${attempt}/3 failed: ${url}: ${download_message}; retrying")
        endif()
    endwhile()

    message(FATAL_ERROR "Verified third-party download failed after 3 attempts: ${url}: ${download_message}")
endfunction()

sunshine_download_verified(
    "https://github.com/${ZAKO_VMOUSE_REPO}/releases/download/${ZAKO_VMOUSE_VERSION}/ZakoVirtualMouse.inf"
    "${ZAKO_VMOUSE_DIR}/ZakoVirtualMouse.inf"
    "0c42096ad1321ac6bc1c8b398ac3f6c3df990b1d7c4cccd9da3c1ec2c54e7fbd"
)
sunshine_download_verified(
    "https://github.com/${ZAKO_VMOUSE_REPO}/releases/download/${ZAKO_VMOUSE_VERSION}/ZakoVirtualMouse.cat"
    "${ZAKO_VMOUSE_DIR}/ZakoVirtualMouse.cat"
    "9e2118bc24f3d4d4382197d81a02c0924e85c7546385c8d678a4b5c025d2543c"
)
sunshine_download_verified(
    "https://github.com/${ZAKO_VMOUSE_REPO}/releases/download/${ZAKO_VMOUSE_VERSION}/ZakoVirtualMouse.cer"
    "${ZAKO_VMOUSE_DIR}/ZakoVirtualMouse.cer"
    "5345f6ee35a9907c84e96e5f4575e8950a498513b35685f1811185f8b44868b7"
)
sunshine_download_verified(
    "https://github.com/${ZAKO_VMOUSE_REPO}/releases/download/${ZAKO_VMOUSE_VERSION}/ZakoVirtualMouse.dll"
    "${ZAKO_VMOUSE_DIR}/ZakoVirtualMouse.dll"
    "d85afe625e100e1d702737e153ad995a8cce21d5f264170d13781fb392e98ce4"
)
sunshine_download_verified(
    "https://github.com/nefarius/nefcon/releases/download/${NEFCON_VERSION}/nefcon_${NEFCON_VERSION}.zip"
    "${NEFCON_ZIP}"
    "625abcdea9e84577d094ab65a8542c9977eb50f2371d216961af01cf4901f172"
)

set(_nefcon_extract "${CMAKE_BINARY_DIR}/__nefcon_extract")
file(REMOVE_RECURSE "${_nefcon_extract}")
file(MAKE_DIRECTORY "${_nefcon_extract}")
execute_process(
    COMMAND "${CMAKE_COMMAND}" -E tar xvf "${NEFCON_ZIP}"
    WORKING_DIRECTORY "${_nefcon_extract}"
    RESULT_VARIABLE __nefcon_extract_result
    ERROR_VARIABLE __nefcon_extract_error)
if(NOT __nefcon_extract_result EQUAL 0)
    message(FATAL_ERROR "Failed to extract pinned nefcon archive: ${__nefcon_extract_error}")
endif()
if(NOT EXISTS "${_nefcon_extract}/x64/nefconw.exe")
    message(FATAL_ERROR "Pinned nefcon archive does not contain x64/nefconw.exe")
endif()
configure_file("${_nefcon_extract}/x64/nefconw.exe" "${NEFCON_EXE}" COPYONLY)
file(REMOVE_RECURSE "${_nefcon_extract}")

install(FILES
    "${CMAKE_SOURCE_DIR}/src_assets/windows/misc/vmouse/install-vmouse.bat"
    "${CMAKE_SOURCE_DIR}/src_assets/windows/misc/vmouse/uninstall-vmouse.bat"
    DESTINATION "scripts/vmouse" COMPONENT assets)
install(FILES
    "${ZAKO_VMOUSE_DIR}/ZakoVirtualMouse.inf"
    "${ZAKO_VMOUSE_DIR}/ZakoVirtualMouse.cat"
    "${ZAKO_VMOUSE_DIR}/ZakoVirtualMouse.cer"
    "${ZAKO_VMOUSE_DIR}/ZakoVirtualMouse.dll"
    DESTINATION "scripts/vmouse/driver" COMPONENT assets)
install(FILES "${NEFCON_EXE}" DESTINATION "tools" COMPONENT assets)
install(FILES "${CMAKE_SOURCE_DIR}/third_party/licenses/zako-virtual-mouse/LICENSE"
    DESTINATION "licenses/zako-virtual-mouse" COMPONENT assets)
install(FILES "${CMAKE_SOURCE_DIR}/third_party/licenses/nefcon/LICENSE"
    DESTINATION "licenses/nefcon" COMPONENT assets)
install(FILES "${CMAKE_SOURCE_DIR}/third_party/notices/ZakoVirtualMouse.md"
    DESTINATION "licenses" COMPONENT assets)

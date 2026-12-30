# NSIS Packaging
# see options at: https://cmake.org/cmake/help/latest/cpack_gen/nsis.html

set(CPACK_NSIS_INSTALLED_ICON_NAME "${PROJECT__DIR}\\\\${PROJECT_EXE}")

# Enable detailed logging only on AMD64
if(CMAKE_SYSTEM_PROCESSOR MATCHES "AMD64")
    set(NSIS_LOGSET_COMMAND "LogSet on")
else()
    set(NSIS_LOGSET_COMMAND "")
endif()

# Reuse Foundation Sunshine's existing install directory for an in-place migration.
# The old Foundation uninstaller is invoked silently by CPack before the new
# installer runs; its /SD IDNO choice retains the existing install tree and
# its legacy tools/vmouse payload. Read the path it recorded before the
# directory page so configuration and the active Zako device can be migrated.
set(CPACK_NSIS_INSTALLER_MUI_ICON_CODE "
!define MUI_PAGE_CUSTOMFUNCTION_PRE PreWelcomePage
Function PreWelcomePage
    ; This code is injected before MUI_PAGE_WELCOME, so CPack's
    ; InstallOptionsPage has not initialized $IS_DEFAULT_INSTALLDIR yet.
    ; Detect an untouched default path directly and preserve explicit /D paths.
    StrCmp "$INSTDIR" "@CPACK_NSIS_INSTALL_ROOT@\\\\@CPACK_PACKAGE_INSTALL_DIRECTORY@" 0 SkipFoundationPathRead
    Push $0
    SetRegView 64
    ReadRegStr $0 HKLM 'SOFTWARE\\\\AlkaidLab\\\\Sunshine' 'InstallDir'
    StrCmp $0 '' DoneFoundationPathRead 0
    IfFileExists '$0\\\\sunshine.exe' SetFoundationInstallPath CheckFoundationServiceBinary
    CheckFoundationServiceBinary:
    IfFileExists '$0\\\\tools\\\\sunshinesvc.exe' SetFoundationInstallPath DoneFoundationPathRead

    SetFoundationInstallPath:
    StrCpy $INSTDIR $0

    DoneFoundationPathRead:
    ; Restore CPack's default 32-bit registry view for its own install/uninstall keys.
    SetRegView 32
    Pop $0
    SkipFoundationPathRead:
FunctionEnd
")

# Extra install commands
# Runs the main setup script which handles all installation tasks
SET(CPACK_NSIS_EXTRA_INSTALL_COMMANDS
        "${CPACK_NSIS_EXTRA_INSTALL_COMMANDS}
        ${NSIS_LOGSET_COMMAND}
        IfSilent install_silent install_interactive
        install_interactive:
        nsExec::ExecToLog \
          '$WINDIR/Sysnative/WindowsPowerShell/v1.0/powershell.exe -NoProfile -ExecutionPolicy Bypass \
          -File \\\"$INSTDIR/scripts/sunshine-setup.ps1\\\" -Action install'
        Pop $R4
        StrCmp $R4 \\\"0\\\" install_done
        MessageBox MB_ICONSTOP \\\"Sunshine setup failed (exit code: $R4). Installation will be stopped.\\\"
        Abort
        install_silent:
        nsExec::ExecToLog \
          '$WINDIR/Sysnative/WindowsPowerShell/v1.0/powershell.exe -NoProfile -ExecutionPolicy Bypass \
          -File \\\"$INSTDIR/scripts/sunshine-setup.ps1\\\" -Action install -Silent'
        Pop $R4
        StrCmp $R4 \\\"0\\\" install_done
        MessageBox MB_ICONSTOP \\\"Sunshine setup failed (exit code: $R4). Installation will be stopped.\\\"
        Abort
        install_done:
        ")

# Extra uninstall commands
# Runs the main setup script which handles all uninstallation tasks
set(CPACK_NSIS_EXTRA_UNINSTALL_COMMANDS
        "${CPACK_NSIS_EXTRA_UNINSTALL_COMMANDS}
        ${NSIS_LOGSET_COMMAND}
        ; CPack runs the previous uninstaller with /S _?=<path> during an upgrade.
        ; Preserve the Zako driver for that flow; a normal uninstall still removes it.
        StrCpy $R5 0
        StrCpy $R0 $CMDLINE
        StrLen $R1 $R0
        StrCpy $R2 0
        vmouse_uninstall_scan:
          StrCpy $R3 $R0 3 $R2
          StrCmp $R3 _?= vmouse_uninstall_upgrade
          IntOp $R2 $R2 + 1
          IntCmp $R2 $R1 vmouse_uninstall_full vmouse_uninstall_scan vmouse_uninstall_full
        vmouse_uninstall_upgrade:
        StrCpy $R5 1
        nsExec::ExecToLog \
          '$WINDIR/Sysnative/WindowsPowerShell/v1.0/powershell.exe -NoProfile -ExecutionPolicy Bypass \
          -File \\\"$INSTDIR/scripts/sunshine-setup.ps1\\\" -Action uninstall -PreserveVmouseDriver'
        Pop $R4
        StrCmp $R4 \\\"0\\\" vmouse_uninstall_upgrade_ok
        MessageBox MB_ICONSTOP \\\"Sunshine cleanup failed (exit code: $R4). Upgrade will be stopped.\\\"
        Abort
        vmouse_uninstall_upgrade_ok:
        Goto vmouse_uninstall_done
        vmouse_uninstall_full:
        nsExec::ExecToLog \
          '$WINDIR/Sysnative/WindowsPowerShell/v1.0/powershell.exe -NoProfile -ExecutionPolicy Bypass \
          -File \\\"$INSTDIR/scripts/sunshine-setup.ps1\\\" -Action uninstall'
        Pop $R4
        StrCmp $R4 \\\"0\\\" vmouse_uninstall_full_ok
        MessageBox MB_ICONSTOP \\\"Sunshine cleanup failed (exit code: $R4). Uninstallation will be stopped.\\\"
        Abort
        vmouse_uninstall_full_ok:
        vmouse_uninstall_done:
        StrCmp $R5 1 vmouse_uninstall_skip_config_prompt
        MessageBox MB_YESNO|MB_ICONQUESTION \
          'Do you want to remove $INSTDIR (this includes the configuration, cover images, and settings)?' \
          /SD IDNO IDNO no_delete
          RMDir /r \\\"$INSTDIR\\\"; skipped if no
        no_delete:
        Goto vmouse_uninstall_config_prompt_done
        vmouse_uninstall_skip_config_prompt:
        ; Major upgrades must retain config, credentials, covers, and pairing data.
        vmouse_uninstall_config_prompt_done:
        ")

# Adding an option for the start menu
set(CPACK_NSIS_MODIFY_PATH OFF)
set(CPACK_NSIS_EXECUTABLES_DIRECTORY ".")
# This will be shown on the installed apps Windows settings
set(CPACK_NSIS_INSTALLED_ICON_NAME "${CMAKE_PROJECT_NAME}.exe")
set(CPACK_NSIS_CREATE_ICONS_EXTRA
        "${CPACK_NSIS_CREATE_ICONS_EXTRA}
        SetOutPath '\$INSTDIR'
        CreateShortCut '\$SMPROGRAMS\\\\$STARTMENU_FOLDER\\\\${CMAKE_PROJECT_NAME}.lnk' \
            '\$INSTDIR\\\\${CMAKE_PROJECT_NAME}.exe' '--shortcut'
        ")
set(CPACK_NSIS_DELETE_ICONS_EXTRA
        "${CPACK_NSIS_DELETE_ICONS_EXTRA}
        Delete '\$SMPROGRAMS\\\\$MUI_TEMP\\\\${CMAKE_PROJECT_NAME}.lnk'
        ")

# Checking for previous installed versions
set(CPACK_NSIS_ENABLE_UNINSTALL_BEFORE_INSTALL "ON")

set(CPACK_NSIS_HELP_LINK "https://docs.lizardbyte.dev/projects/sunshine/latest/md_docs_2getting__started.html")
set(CPACK_NSIS_URL_INFO_ABOUT "${CMAKE_PROJECT_HOMEPAGE_URL}")
set(CPACK_NSIS_CONTACT "${CMAKE_PROJECT_HOMEPAGE_URL}/support")

set(CPACK_NSIS_MENU_LINKS
        "https://docs.lizardbyte.dev/projects/sunshine" "Sunshine documentation"
        "https://app.lizardbyte.dev" "LizardByte Web Site"
        "https://app.lizardbyte.dev/support" "LizardByte Support")
set(CPACK_NSIS_MANIFEST_DPI_AWARE true)

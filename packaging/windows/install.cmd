@echo off
setlocal
set "CIPHERBOOK_INSTALL_LOG=%TEMP%\Cipherbook-installer.log"
> "%CIPHERBOOK_INSTALL_LOG%" echo [%DATE% %TIME%] Starting Cipherbook installer
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" >> "%CIPHERBOOK_INSTALL_LOG%" 2>&1
set "CIPHERBOOK_INSTALL_EXIT=%ERRORLEVEL%"
>> "%CIPHERBOOK_INSTALL_LOG%" echo [%DATE% %TIME%] Exit code %CIPHERBOOK_INSTALL_EXIT%
exit /b %CIPHERBOOK_INSTALL_EXIT%

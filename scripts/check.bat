@echo off
setlocal enableextensions enabledelayedexpansion
:: Sandboxie-VP9-Fix :: installation verifier
:: Confirms every part of the VP9 fix is correctly in place:
::   1. The three DLLs in the codec folder
::   2. The shim's COM registration (InprocServer32 + ThreadingModel)
::   3. The InjectDll64 directive in Sandboxie.ini
::   4. The Sandboxie service is running
:: Usage:  check.bat [sandboxie_folder]    (prompts for the folder if omitted)

set "CODEC=C:\VP9Codecs"
set "CLSID={4E9F2A7B-8C3D-4B1E-9A6F-3D5C2E1F0A8B}"

echo.
echo ============================================
echo   Sandboxie-VP9-Fix :: installation check
echo ============================================
echo   Codec folder : %CODEC%
echo   Shim CLSID   : %CLSID%
echo.

:: optional arg overrides the interactive prompt
if not "%~1"=="" set "SBIE_DIR=%~1"
call :ask_sbie_dir
if errorlevel 1 ( echo Aborted. & pause & exit /b 1 )
echo   Sandboxie    : %INI%
echo.

set /a PASS=0
set /a FAIL=0

call :check_file "vp9local.dll"
call :check_file "vp9shim.dll"
call :check_file "msvp9dec_store.dll"
call :check_reg_default
call :check_reg_threading
call :check_inject
call :check_svc

echo.
echo --------------------------------------------
echo   Result: %PASS% passed, %FAIL% failed
if %FAIL%==0 (
  echo   [ OK ]  All parts installed correctly.
) else (
  echo   [ !! ]  %FAIL% check^(s^) failed - review above.
  echo          See the WRITEUP "Critical Gotchas" section:
  echo            #1 SbieSvc restart   #2 C:\VP9Codecs path
  echo            #3 MFTRegisterLocalByCLSID
)
echo --------------------------------------------
echo.
echo   For a live end-to-end test, run mfwait.exe inside
echo   the box and look for "VP9 : 1" (WRITEUP, Verification).
echo.
pause
exit /b 0


:: ================= subroutines =================
:ask_sbie_dir
:: auto-detect default Sandboxie folder from the SbieSvc service path
set "_DEF="
set "_RAW="
for /f "tokens=2,*" %%a in ('reg query "HKLM\SYSTEM\CurrentControlSet\Services\SbieSvc" /v ImagePath 2^>nul ^| findstr /i "ImagePath"') do set "_RAW=%%b"
if defined _RAW for %%F in (!_RAW!) do ( set "_DEF=%%~dpF" & goto :sbie_found )
:sbie_found
if defined _DEF if "!_DEF:~-1!"=="\" set "_DEF=!_DEF:~0,-1!"
if not defined _DEF if exist "%ProgramFiles%\Sandboxie-Plus\Sandboxie.ini" set "_DEF=%ProgramFiles%\Sandboxie-Plus"
if not defined _DEF if exist "%ProgramFiles%\Sandboxie\Sandboxie.ini" set "_DEF=%ProgramFiles%\Sandboxie"
if not defined _DEF set "_DEF=%ProgramFiles%\Sandboxie-Plus"
:_dirloop
if exist "!SBIE_DIR!\Sandboxie.ini" ( set "INI=!SBIE_DIR!\Sandboxie.ini" & exit /b 0 )
echo.
if defined SBIE_DIR echo  Sandboxie.ini not found in: "!SBIE_DIR!"
echo  Detected Sandboxie folder: !_DEF!
set "_IN="
set /p "_IN= Enter Sandboxie folder (ENTER=use detected, Q=quit): "
if /i "!_IN!"=="Q" exit /b 1
if "!_IN!"=="" (set "SBIE_DIR=!_DEF!") else (set "SBIE_DIR=!_IN!")
goto :_dirloop

:check_file
set "F=%CODEC%\%~1"
if exist "%F%" (
  echo   [PASS]  file: %~1
  set /a PASS+=1
) else (
  echo   [FAIL]  MISSING file: %F%
  set /a FAIL+=1
)
goto :eof

:check_reg_default
set "REGVAL="
for /f "tokens=2,*" %%a in ('reg query "HKLM\SOFTWARE\Classes\CLSID\%CLSID%\InprocServer32" /ve 2^>nul ^| findstr /i "REG_SZ"') do set "REGVAL=%%b"
if /i "!REGVAL!"=="%CODEC%\vp9shim.dll" (
  echo   [PASS]  reg InprocServer32 = !REGVAL!
  set /a PASS+=1
) else (
  echo   [FAIL]  reg InprocServer32 missing or wrong
  if defined REGVAL echo          found : !REGVAL!
  echo          want  : %CODEC%\vp9shim.dll
  set /a FAIL+=1
)
goto :eof

:check_reg_threading
set "TMVAL="
for /f "tokens=2,*" %%a in ('reg query "HKLM\SOFTWARE\Classes\CLSID\%CLSID%\InprocServer32" /v ThreadingModel 2^>nul ^| findstr /i "REG_SZ"') do set "TMVAL=%%b"
if /i "!TMVAL!"=="Both" (
  echo   [PASS]  reg ThreadingModel = Both
  set /a PASS+=1
) else (
  echo   [FAIL]  reg ThreadingModel missing or not "Both"
  set /a FAIL+=1
)
goto :eof

:check_inject
:: INI already resolved by :ask_sbie_dir
set "INJLINE="
set "INJOK="
for /f "delims=" %%L in ('type "%INI%" 2^>nul ^| findstr /i /c:"InjectDll64="') do (
  set "INJLINE=%%L"
  echo %%L | findstr /i /c:"vp9local.dll" >nul && set "INJOK=1"
)
if defined INJOK (
  echo   [PASS]  !INJLINE!
  set /a PASS+=1
) else (
  echo   [FAIL]  no InjectDll64=...vp9local.dll in Sandboxie.ini
  echo          add to your box section: InjectDll64=%CODEC%\vp9local.dll
  echo          then restart SbieSvc ^(gotcha #1^)
  set /a FAIL+=1
)
goto :eof

:check_svc
sc query SbieSvc | findstr /i "RUNNING" >nul
if %errorlevel%==0 (
  echo   [PASS]  SbieSvc is running
  set /a PASS+=1
) else (
  echo   [FAIL]  SbieSvc is NOT running -- injection won't work
  echo          start it:  net start SbieSvc
  set /a FAIL+=1
)
goto :eof

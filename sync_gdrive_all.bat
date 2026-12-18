@echo off
setlocal enabledelayedexpansion
cd /d "%~dp0"

set "RSCRIPT_EXE="
where Rscript.exe >nul 2>nul
if %ERRORLEVEL%==0 (
    for /f "delims=" %%I in ('where Rscript.exe') do set "RSCRIPT_EXE=%%I"
)

if not defined RSCRIPT_EXE (
    for /d %%D in ("C:\Program Files\R\R-*") do (
        if exist "%%~D\bin\Rscript.exe" set "RSCRIPT_EXE=%%~D\bin\Rscript.exe"
    )
)

if not defined RSCRIPT_EXE (
    echo [ERRO] Rscript.exe nao encontrado no PATH nem em C:\Program Files\R\
    exit /b 1
)

echo Usando Rscript: "%RSCRIPT_EXE%"
"%RSCRIPT_EXE%" "R\sync_gdrive_all.R"
set "EXIT_CODE=%ERRORLEVEL%"

if /i "%~1"=="--no-pause" exit /b %EXIT_CODE%
echo.
if %EXIT_CODE% NEQ 0 (
    echo [ERRO] Sincronizacao falhou com codigo %EXIT_CODE%.
) else (
    echo [OK] Sincronizacao completa finalizada.
)
pause
exit /b %EXIT_CODE%

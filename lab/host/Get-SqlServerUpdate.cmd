@echo off
rem LAB ONLY: downloads SQL Server CU packages into D:\VMWAREs\SQLSetup\Updates (no admin needed)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Get-SqlServerUpdate.ps1" %*
echo.
pause

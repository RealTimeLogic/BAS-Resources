@echo off
setlocal
rem Run inside the fresh MakoBuild or XedgeBuild staging directory.
set "src=..\..\src\opcua"
set "dst=.lua\opcua"
if "%~1"=="0" goto skip
if "%~1"=="2" goto skip
if "%~1"=="1" (
    echo Including full OPC UA.
    robocopy "%src%" "%dst%" *.lua /s /njh /njs /ndl /nfl /r:0 /w:0
    if errorlevel 8 exit /b 1
    exit /b 0
)
if not "%~1"=="3" (
    echo BA_ENABLE_LUA_OPCUA must be 0, 1, 2, or 3. 1>&2
    exit /b 1
)
echo Including minimal OPC UA.
if not exist "%~dp0opcua-min.txt" exit /b 1
for /f "usebackq tokens=1,*" %%D in ("%~dp0opcua-min.txt") do (
    if not exist "%src%\%%D\*.lua" exit /b 1
    if "%%E"=="" (
        robocopy "%src%\%%D" "%dst%\%%D" *.lua /njh /njs /ndl /nfl /r:0 /w:0
    ) else (
        robocopy "%src%\%%D" "%dst%\%%D" *.lua /xf %%E /njh /njs /ndl /nfl /r:0 /w:0
    )
    if errorlevel 8 exit /b 1
)
exit /b 0

:skip
echo Skipping bundled OPC UA.
exit /b 0

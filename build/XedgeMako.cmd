@echo off
setlocal
pushd "%~dp0" || exit /b 1

where /q zip.exe
if ERRORLEVEL 1 (
   echo Adding ..\tools\windows to path.
   set "PATH=%~dp0..\tools\windows;%PATH%"
)
where /q zip.exe
if ERRORLEVEL 1 (
   echo zip.exe not found in the path.
   goto BuildFailed
)

if exist "Xedge.zip" del /q "Xedge.zip"
if exist "XedgeBuild" rmdir /s /q "XedgeBuild"
mkdir "XedgeBuild" || goto BuildFailed
cd "XedgeBuild" || goto BuildFailed
xcopy ..\..\src\xedge . /eq || goto BuildFailed
rem ACME modules are supplied by the matching Mako resource package.
del /q README.md .config
rmdir /s /q .certificate

call "%~dp0resource-zip.cmd" "../Xedge.zip" no xedge || goto BuildFailed
cd .. || goto BuildFailed
echo Created %~dp0Xedge.zip
popd
endlocal
exit /b 0

:BuildFailed
echo Xedge Mako package build failed.
popd
endlocal
exit /b 1

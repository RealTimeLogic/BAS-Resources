@echo off
setlocal DisableDelayedExpansion
rem Run from the populated resource directory. The archive is outside that directory.
set "archive=%~f1"
set "standalone=%~2"
set "mode="
if /i "%standalone%"=="yes" if /i "%XEDGE_PRECOMPILE_LUA%"=="yes" set "mode=bytecode"
rem The optional third argument selects the JavaScript and CSS task.
if not "%~3"=="" (
   call :MinifyWeb "%~3" || exit /b 1
)
echo Creating the zip file
if not defined BAS_MINIFY_LUA set "BAS_MINIFY_LUA=%~2"
if /i not "%standalone%"=="yes" if /i not "%BAS_MINIFY_LUA%"=="yes" goto Standard

set "probe=assert(_VERSION=='Lua 5.5' and os.files and os.stat and require('lpeg'))"
if /i "%standalone%"=="yes" set "probe=%probe% assert(ba.openio and ba.mkio)"
set "xlua=%~dp0..\tools\windows\xlua.exe"
"%xlua%" -e "%probe%" >nul 2>&1 && goto Compress
for /f "delims=" %%i in ('where xlua.exe 2^>nul') do (
   "%%i" -e "%probe%" >nul 2>&1 && (
      set "xlua=%%i"
      goto Compress
   )
)
if defined mode goto BytecodeFailed
echo Warning: no compatible xlua. Using zip with the original Lua files. 1>&2
goto Standard

:Compress
if not defined mode if /i not "%BAS_MINIFY_LUA%"=="yes" goto Pack
set "scratch=%CD%.luamin.%RANDOM%-%RANDOM%"
mkdir "%scratch%" || goto StageFailed
xcopy . "%scratch%\" /E /I /H /Q /Y >nul || goto CompressFailed
pushd "%scratch%" || goto CompressFailed
"%xlua%" "%~dp0luapack.lua" . %mode% || (
   popd
   goto CompressFailed
)
call :Pack
set "result=%errorlevel%"
popd
rmdir /s /q "%scratch%"
exit /b %result%

:CompressFailed
rmdir /s /q "%scratch%"
:StageFailed
if defined mode goto BytecodeFailed
echo Warning: Lua minification failed. Packaging original Lua files. 1>&2
:Pack
if /i not "%standalone%"=="yes" goto Standard
set "PATH=%PATH%;%ProgramFiles%\7-Zip"
"%xlua%" "%~dp0xedgezip.lua" "%archive%"
exit /b %errorlevel%

:BytecodeFailed
echo Xedge bytecode build failed. Check xlua and the staged Lua files. 1>&2
exit /b 1

:Standard
echo Creating ZIP with zip.exe (level 9).
zip.exe -D -X -q -u -r -9 "%archive%" .
exit /b %errorlevel%

:MinifyWeb
if "%~1"=="mako" (
   set "minify=%MinifyMakoZip%"
) else if "%~1"=="xedge" (
   set "minify=%MinifyXedgeZip%"
) else (
   exit /b 1
)
if /i "%minify%"=="yes" goto RunMinifier
if /i "%minify%"=="no" goto SkipMinifier
choice /C YN /M "Do you want to minify JS and CSS (requires Node.js and npm) "
if errorlevel 3 exit /b 1
if errorlevel 2 goto SkipMinifier
if not errorlevel 1 exit /b 1
:RunMinifier
where /q npm || (
   echo npm not found in the path. Skipping minification.
   exit /b 0
)
call npm install --silent || exit /b 1
call npm run minify-%~1
exit /b %errorlevel%

:SkipMinifier
echo Minification skipped.
exit /b 0

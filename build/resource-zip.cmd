@echo off
setlocal DisableDelayedExpansion
rem Run from the populated resource directory. The archive is outside that directory.
set "archive=%~f1"
if not defined BAS_MINIFY_LUA set "BAS_MINIFY_LUA=%~2"
if /i not "%BAS_MINIFY_LUA%"=="yes" goto PackOriginal

set "probe=assert(_VERSION=='Lua 5.5' and os.files and os.stat and require('lpeg'))"
set "xlua=%~dp0..\tools\windows\xlua.exe"
"%xlua%" -e "%probe%" >nul 2>&1 && goto Compress
for /f "delims=" %%i in ('where xlua.exe 2^>nul') do (
   "%%i" -e "%probe%" >nul 2>&1 && (
      set "xlua=%%i"
      goto Compress
   )
)
echo Warning: no compatible xlua with LPeg. Packaging original Lua files. 1>&2
goto PackOriginal

:Compress
set "scratch=%CD%.luamin.%RANDOM%-%RANDOM%"
mkdir "%scratch%" || goto StageFailed
xcopy . "%scratch%\" /E /I /H /Q /Y >nul || goto CompressFailed
pushd "%scratch%" || goto CompressFailed
"%xlua%" "%~dp0luapack.lua" . || (
   popd
   goto CompressFailed
)
zip.exe -D -X -q -u -r -9 "%archive%" .
set "result=%errorlevel%"
popd
rmdir /s /q "%scratch%"
exit /b %result%

:CompressFailed
rmdir /s /q "%scratch%"
:StageFailed
echo Warning: Lua minification failed. Packaging original Lua files. 1>&2
:PackOriginal
zip.exe -D -X -q -u -r -9 "%archive%" .
exit /b %errorlevel%

@echo off
rem SPDX-License-Identifier: Apache-2.0 AND BSD-2-Clause
rem SPDX-FileCopyrightText: 2026 Daniel Gardiner d/b/a FractalSQLabs
rem
rem mcp\scripts\windows\build-asan.bat: the ASan build of the MCP server.
rem Same tree and link posture as build.bat, plus /fsanitize=address with cl.exe,
rem the toolchain that builds fractalsql.dll for the -Asan leg, so the server
rem and the extension it loads share one ASan runtime. /Od keeps the optimizer
rem from deleting the out-of-bounds accesses the sanitizer should report.
rem
rem Usage: build-asan.bat [output-dir]   (default: dist\windows-mcp-asan in mcp\)

setlocal enabledelayedexpansion
set SCRIPT_DIR=%~dp0
set MCP_DIR=%SCRIPT_DIR%..\..
set REPO_DIR=%MCP_DIR%\..
set OUTDIR=%~1
if "%OUTDIR%"=="" set OUTDIR=%MCP_DIR%\dist\windows-mcp-asan

rem Save the caller's VCPKG_ROOT before vcvars64.bat runs -- see
rem build.bat's identical comment: newer VS versions' vcvars64.bat sets
rem its own VCPKG_ROOT (VS's bundled, usually-empty vcpkg), clobbering
rem whatever the caller already pointed at a real openssl install.
set INCOMING_VCPKG_ROOT=%VCPKG_ROOT%
set VSWHERE=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe
set VSPATH=
if exist "%VSWHERE%" (
  for /f "usebackq tokens=*" %%i in (`"%VSWHERE%" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set VSPATH=%%i
)
if "%VSPATH%"=="" set VSPATH=C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools
if not exist "%VSPATH%\VC\Auxiliary\Build\vcvars64.bat" (
  echo FATAL: no Visual Studio 2022 VC tools found 1>&2
  exit /b 1
)
call "%VSPATH%\VC\Auxiliary\Build\vcvars64.bat" >nul 2>&1
if errorlevel 1 exit /b 1
if not "%INCOMING_VCPKG_ROOT%"=="" set VCPKG_ROOT=%INCOMING_VCPKG_ROOT%

set OPENSSL_DIR=%VCPKG_ROOT%\installed\x64-windows-static
if not exist "%OPENSSL_DIR%\include\openssl\evp.h" (
  set CANDIDATE=%REPO_DIR%\..\vcpkg
  if exist "!CANDIDATE!\installed\x64-windows-static\include\openssl\evp.h" set OPENSSL_DIR=!CANDIDATE!\installed\x64-windows-static
)
if not exist "%OPENSSL_DIR%\include\openssl\evp.h" (
  echo FATAL: OpenSSL for MSVC not found: run vcpkg install openssl:x64-windows-static 1>&2
  exit /b 1
)
set SQLITE_DIR=%REPO_DIR%\deps\sqlite
if not exist "%SQLITE_DIR%\sqlite3.c" (
  echo FATAL: vendored amalgamation not found 1>&2
  exit /b 1
)

if not exist "%OUTDIR%" mkdir "%OUTDIR%"

rem The linker reuses an output PDB left by an earlier build when it finds
rem one, and a PDB written by a different toolchain (an older MSVC, or
rem clang-cl) carries a format the current linker refuses: LNK1207
rem "incompatible PDB format ... delete and rebuild" -- a build failure
rem with nothing wrong in the source, and one that recurs on every run
rem until the file is removed by hand. The PDB is an output of the link
rem below, so remove the previous one before building.
if exist "%OUTDIR%\fractalsql-sqlite-mcp.pdb" del /q "%OUTDIR%\fractalsql-sqlite-mcp.pdb"

rem /Zi also makes the COMPILER write a debug database, and it defaults to
rem vc140.pdb in the working directory -- the repository root, for this
rem harness -- where it is untracked litter and where a copy left by an older
rem MSVC breaks the next build with C1051 ("program database file ... has an
rem obsolete format, delete it and recompile"). Keep it in this build's own
rem output directory and start from a clean one.
if exist "%OUTDIR%\vc140.pdb" del /q "%OUTDIR%\vc140.pdb"

rem /DNOMINMAX suppresses windows.h's function-like min()/max() macros so they
rem do not rewrite std::min/std::max -- see build.bat for the full rationale.
cl.exe /nologo /std:c++17 /utf-8 /EHsc /MT /Od /W3 /Zi /Fd"%OUTDIR%\vc140.pdb" /fsanitize=address /DNOMINMAX ^
  /DFSQL_MCP_VERSION="\"2.0.17\"" ^
  /I "%MCP_DIR%\vendor" /I "%MCP_DIR%\src" /I "%SQLITE_DIR%" ^
  /I "%OPENSSL_DIR%\include" ^
  "%SQLITE_DIR%\sqlite3.c" ^
  "%MCP_DIR%\src\*.cpp" "%MCP_DIR%\src\adapters\*.cpp" ^
  /Fo"%OUTDIR%\\" ^
  /Fe"%OUTDIR%\fractalsql-sqlite-mcp.exe" ^
  /link /STACK:8388608 /DEBUG /LIBPATH:"%OPENSSL_DIR%\lib" libssl.lib libcrypto.lib ws2_32.lib advapi32.lib user32.lib crypt32.lib
if errorlevel 1 (
  echo FATAL: asan mcp build failed 1>&2
  exit /b 1
)

rem The exe imports the ASan runtime DLL by name. Stage the toolset's own copy
rem next to it so the loader never picks a same-named DLL from elsewhere on PATH.
copy /y "%VCToolsInstallDir%bin\Hostx64\x64\clang_rt.asan_dynamic-x86_64.dll" "%OUTDIR%\" >nul
if errorlevel 1 (
  echo FATAL: could not stage the ASan runtime DLL 1>&2
  exit /b 1
)
echo asan mcp build OK: %OUTDIR%\fractalsql-sqlite-mcp.exe
REM The server looks for its two drift locks beside the executable when no path is configured, so
REM a server started from this directory is checked against the locks this build was made with.
REM The Windows build puts the executable in a separate output directory, so the locks are copied
REM there: a stale copy left in the tree from an earlier build would make the server refuse to
REM start (a schema-hash mismatch is a hard failure).
for %%L in (.mcp-schema-lock .mcp-safety-annotations-lock) do (
  if exist "%MCP_DIR%\%%L" copy /y "%MCP_DIR%\%%L" "%OUTDIR%\%%L" >nul
)

endlocal
exit /b 0
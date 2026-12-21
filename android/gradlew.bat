@echo off
setlocal EnableExtensions
set "GRADLE_VERSION=9.5.0"
set "GRADLE_SHA256=553c78f50dafcd54d65b9a444649057857469edf836431389695608536d6b746"
set "CACHE_ROOT=%USERPROFILE%\.gradle\wrapper\dists\noryx-gradle-%GRADLE_VERSION%"
set "GRADLE_HOME=%CACHE_ROOT%\gradle-%GRADLE_VERSION%"
if not exist "%GRADLE_HOME%\bin\gradle.bat" (
  if not exist "%CACHE_ROOT%" mkdir "%CACHE_ROOT%"
  if errorlevel 1 exit /b 1
  echo Downloading pinned Gradle %GRADLE_VERSION% distribution...
  powershell -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; $root='%CACHE_ROOT%'; $zip=Join-Path $root 'gradle-bin.zip'; Invoke-WebRequest -Uri 'https://services.gradle.org/distributions/gradle-%GRADLE_VERSION%-bin.zip' -OutFile $zip; $actual=(Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant(); if ($actual -ne '%GRADLE_SHA256%') { Remove-Item -LiteralPath $zip -Force; throw 'Gradle SHA-256 mismatch. Archive removed.' }; Expand-Archive -LiteralPath $zip -DestinationPath $root -Force; Remove-Item -LiteralPath $zip -Force"
  if errorlevel 1 exit /b 1
)
call "%GRADLE_HOME%\bin\gradle.bat" %*
exit /b %ERRORLEVEL%

@echo off
set "LJ=%LOCALAPPDATA%\Programs\LuaJIT\bin\luajit.exe"
if not exist "%LJ%" set "LJ=luajit"
"%LJ%" "%~dp0browser\main.lua" %*
if errorlevel 1 pause

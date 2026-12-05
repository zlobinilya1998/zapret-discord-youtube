@echo off
chcp 65001 > nul
call "%~dp0..\service.bat" wow_realms
exit /b

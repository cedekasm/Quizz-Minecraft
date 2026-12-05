@echo off
title Quiz des Blocs - generation de la banque de questions
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0generer-banque.ps1" %*
pause

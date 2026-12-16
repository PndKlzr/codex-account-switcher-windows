@echo off
setlocal
title Instalar Codex Account Switcher

set "INSTALLER=%~dp0scripts\windows\Install-CodexDesktopProfiles.ps1"
if not exist "%INSTALLER%" (
    echo Nao encontrei os arquivos internos do instalador.
    echo Extraia o ZIP inteiro antes de executar Instalar.cmd.
    echo.
    pause
    exit /b 2
)

echo Instalando ou atualizando o Codex Account Switcher...
echo O instalador preserva a lista de contas e as autenticacoes existentes.
echo.
powershell.exe -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File "%INSTALLER%"
set "RESULT=%ERRORLEVEL%"

if not "%RESULT%"=="0" (
    echo.
    echo A instalacao nao foi concluida. Anote a mensagem acima e tente novamente.
    echo Nenhum aplicativo sera encerrado automaticamente.
    echo.
    pause
    exit /b %RESULT%
)

echo.
echo Concluido. No uso diario, abra somente o atalho Codex Alternar Conta.
echo Ele abre o seletor sem deixar uma janela de console aparente.
echo.
pause
exit /b 0

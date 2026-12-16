# Homologação local no Windows

O script local de homologação prepara uma instalação reversível do checkout atual. Ele não fecha aplicativos: recusa prosseguir enquanto `ChatGPT.exe` ou `Codex.exe` estiver em execução. Faz o backup direcionado, valida a cópia, mostra o resultado e só instala após aprovação explícita. Autenticações são copiadas como arquivos e nunca exibidas nem interpretadas.

## Executar após fechar os aplicativos

Feche ChatGPT e Codex normalmente, finalize os trabalhos ativos e abra um PowerShell. Rode este comando:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\windows\Invoke-CodexSwitcherHomologation.ps1"
```

O comando pede `BACKUP` antes de iniciar. Ele confere o espaço livre com uma reserva de 1 GiB, executa `-WhatIf` no instalador e copia apenas:

- `accounts.json`, estado do alternador e seus possíveis arquivos temporários de gravação;
- autenticação compartilhada e `auth.json` das contas, com arquivos laterais, exceto `auth.json.lock`;
- diário, recuperação, backups e quarentena da troca de autenticação;
- diário e estágio protegido de importação portátil, se houver uma importação interrompida;
- a instalação anterior e resíduos de atualização interrompida, se existirem;
- os atalhos da Área de Trabalho e do Menu Iniciar.

As pastas das contas são registradas, mas não copiadas recursivamente; os arquivos `auth.json*` de cada conta, inclusive contas importadas, são copiados. A pasta `.portable-import` também é copiada caso contenha o diário/estágio de uma importação interrompida. O script usa o mutex existente do alternador durante a captura e o libera antes de pedir aprovação da instalação. Sessões, históricos, bancos, worktrees, runtimes e caches ficam de fora. O backup vai para `%LOCALAPPDATA%\CodexSwitcher-Homologation\<data-hora>`, com ACL local restrita, manifesto e `homologation.log`. Cada arquivo copiado é comparado por SHA-256; hashes não são gravados nem exibidos.

Após o backup verificado, o script mostra o caminho e pede `INSTALAR`. Qualquer outra resposta deixa o backup no lugar e cancela a instalação. Se houver falha, o script para, registra a etapa, mantém o backup (mesmo parcial) e apresenta o caminho de recuperação. Ele não encerra processos nem apaga dados.

## Voltar à versão anterior

Se a instalação falhar ou precisar ser revertida, feche ChatGPT e Codex normalmente. Use o caminho do backup mostrado pelo script. A instalação estável anterior é preservada sob `profiles\app` dentro do backup, se existia. Se não havia instalação estável, os atalhos e arquivos do programa anteriores também são preservados; nesse caso, mova a instalação nova para `app.failed-*` (não apague) e restaure os atalhos guardados em `shortcut-desktop` e `shortcut-start-menu`.

Este bloco automatiza a recuperação dos arquivos do programa e dos atalhos; não restaura autenticações nem reverte alternâncias feitas após o backup. Execute-o em uma sessão do PowerShell aberta na raiz do checkout:

```powershell
$backupRoot = Read-Host 'Cole o caminho do backup verificado'
$installRoot = Join-Path $env:LOCALAPPDATA 'CodexProfiles\app'
if (Get-Process -Name ChatGPT,Codex -ErrorAction SilentlyContinue) { throw 'Feche ChatGPT e Codex normalmente antes de restaurar os arquivos.' }
$manifest = Get-Content -LiteralPath (Join-Path $backupRoot 'manifest.json') -Raw | ConvertFrom-Json
$oldAppEntry = @($manifest | Where-Object { $_.Source -eq $installRoot }) | Select-Object -First 1
$oldApp = if ($oldAppEntry -and $oldAppEntry.Existed) { $oldAppEntry.Backup } else { $null }
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$failedApp = "$installRoot.failed-$stamp"
$partialApp = "$installRoot.partial-$stamp"
if (Test-Path -LiteralPath $installRoot -PathType Container) { [IO.Directory]::Move($installRoot, $failedApp) }
if ($oldApp) {
    try {
        & (Join-Path $env:SystemRoot 'System32\robocopy.exe') $oldApp $installRoot /E /COPY:DAT /DCOPY:DAT /R:1 /W:1 /XJ /NFL /NDL /NJH /NJS /NP
        if ($LASTEXITCODE -ge 8) { throw "Falha ao restaurar a instalação anterior (Robocopy $LASTEXITCODE)." }
    }
    catch {
        if (Test-Path -LiteralPath $installRoot -PathType Container) { [IO.Directory]::Move($installRoot, $partialApp) }
        if (Test-Path -LiteralPath $failedApp -PathType Container) { [IO.Directory]::Move($failedApp, $installRoot) }
        throw
    }
}
foreach ($entry in @($manifest | Where-Object { $_.Bucket -like 'shortcut-*' -and $_.Existed })) {
    New-Item -ItemType Directory -Path (Split-Path -Parent $entry.Source) -Force | Out-Null
    Copy-Item -LiteralPath $entry.Backup -Destination $entry.Source -Force
}
if ($oldApp) { "Instalação anterior restaurada; a nova foi preservada em $failedApp" }
else { "Checkout anterior e atalhos restaurados; a instalação nova foi preservada em $failedApp" }
```
## Migração e estimativa atual

Se `accounts.json` existir, a instalação preserva o cadastro atual. O script interrompe se esse arquivo estiver ausente ou inválido, para não iniciar uma migração ambígua. O script calcula o tamanho do backup e verifica o espaço livre no computador de destino, mantendo uma reserva de 1 GiB depois da cópia.

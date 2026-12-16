# Estrutura do ZIP de distribuição

O ativo de Release será um ZIP comum do Windows, sem instalador adicional. A raiz contém somente os pontos de entrada e a licença; os arquivos de implementação permanecem nas pastas internas:

```text
Codex-Account-Switcher/
├── Instalar.cmd              # ponto de entrada de instalação/atualização
├── LEIA-ME.txt               # instruções para usuários
├── LICENSE
├── scripts/
│   └── windows/              # instalador e launchers internos
└── src/
    └── CodexProfiles/        # módulos internos do alternador
```

Para montar manualmente o ativo de Release pelo Explorador de Arquivos, copie para uma pasta vazia os itens acima e apenas estes arquivos internos:

- `scripts/windows/Install-CodexDesktopProfiles.ps1`
- `scripts/windows/Start-CodexAccountSwitcher.ps1`
- `scripts/windows/Start-CodexAccountSwitcher.vbs`
- `scripts/windows/Start-CodexDesktopProfile.ps1` (compatibilidade com o modo legado preservado)
- `src/CodexProfiles/CodexSwitcherCore.psm1`
- `src/CodexProfiles/CodexProfiles.psm1`
- `src/CodexProfiles/CodexProfiles.psd1`

O instalador calcula o diretório-base a partir de `scripts/windows`, portanto essa hierarquia interna deve permanecer intacta. O nome da pasta externa é ilustrativo; não mude os caminhos internos.

Não inclua no ZIP checkout `.git`, `tests`, `docs`, o script local `Invoke-CodexSwitcherHomologation.ps1`, configurações da máquina, pastas `%USERPROFILE%\.codex` ou `%LOCALAPPDATA%\CodexProfiles`, autenticações, bancos, logs, backups, quarentenas ou arquivos exportados `*.codexaccounts`. A licença e as instruções ficam no topo, junto de `Instalar.cmd`.

Na primeira instalação, o usuário extrai o ZIP inteiro e executa `Instalar.cmd`. Para o uso diário, o instalador cria os atalhos **Codex Alternar Conta** na Área de Trabalho e no Menu Iniciar. Eles chamam o launcher VBS com `wscript.exe`; PowerShell é iniciado oculto e não aparece console durante o uso normal.

Exportação/importação portátil usa os módulos de core e a interface que já fazem parte deste manifesto; não exige novo executável, framework ou dependência. `LEIA-ME.txt` acompanha as instruções resumidas para usuários. O guia detalhado está em `docs/Contas-Portateis.md` no repositório, mas a pasta `docs` não precisa ser distribuída junto do produto. O instalador existente já copia os dois arquivos atualizados para a instalação estável.

Este documento define o layout e o manifesto de arquivos para uma Release. O ZIP de homologação local é gerado fora do checkout; isso não publica nem cria uma Release.

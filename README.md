# Codex Profiles — contas no ChatGPT desktop

O **Codex Alternar Conta** organiza as contas do app ChatGPT da Microsoft Store em botões. **Trabalho** e **Pessoal** aparecem por padrão; você pode adicionar outras contas pelo seletor. Cada conta guarda seu login separadamente. O alternador usa o app e o armazenamento local habituais; use uma conta por vez.

## O que fica separado e o que é compartilhado

- A lista de contas e nomes fica em `%LOCALAPPDATA%\CodexProfiles\accounts.json`; ela não contém credenciais. Cada login salvo fica em `%LOCALAPPDATA%\CodexProfiles\<perfil>\auth.json`. Ao alternar, o script salva o `auth.json` atual no perfil de origem e instala o login escolhido em `%USERPROFILE%\.codex\auth.json`.
- O alternador principal não define `CODEX_HOME` nem `CODEX_SQLITE_HOME`, não copia bancos SQLite, chats ou pastas de projetos e não sincroniza metadados de projetos. Para localizar o `auth.json`, ele usa `CODEX_HOME` se essa variável estiver definida no processo; caso contrário, usa `%USERPROFILE%\.codex`. Ele troca somente a autenticação e orienta você a abrir o ChatGPT pelo atalho habitual. Os chats e projetos exibidos dependem do armazenamento local que o próprio app usa para esse usuário do Windows.
- Trate `%USERPROFILE%\.codex` e os arquivos `auth.json` como dados privados: o diretório padrão do Codex pode conter configuração, autenticação e sessões. Não compartilhe essas pastas nem as envie ao Git.

## Modo de perfis paralelos (legado)

O instalador principal acima usa apenas o alternador de autenticação. O script separado `New-CodexDesktopProfile.ps1` cria perfis paralelos com cópia do app e diretórios de interface separados. Nesse modo, o launcher aponta `CODEX_HOME` e `CODEX_SQLITE_HOME` para `%USERPROFILE%\.codex` e tenta importar/exportar a lista e a organização de projetos por `%LOCALAPPDATA%\CodexProfiles\shared-project-registry.json`. As pastas dos projetos não são copiadas.

O uso de `CODEX_SQLITE_HOME` pelo app desktop não é garantido pela documentação oficial, que descreve a variável para a CLI e o app-server. Trate esse modo como experimental, use uma instância de cada vez e confirme no app se chats e projetos conhecidos continuam visíveis. A cópia inicial do estado de projetos fica em `project-sync-backups` dentro de `%LOCALAPPDATA%\CodexProfiles`.

## Como alternar

1. Abra **Codex Alternar Conta**. Os botões mostram **Login salvo**, **Configurar** ou **Salvar login**.
2. Para trocar de conta, clique no botão desejado. Se o ChatGPT estiver aberto, confirme que pode fechá-lo. Se ele não fechar em 30 segundos, o alternador pergunta antes de encerrar à força.
3. Para **Login salvo**, aguarde a confirmação e abra o ChatGPT pelo atalho habitual.
4. Para **Configurar**, o alternador prepara o primeiro acesso e mostra a instrução. Ele não abre outra janela: abra o ChatGPT pelo atalho habitual e entre na conta correspondente ao nome do botão.
5. Depois do login, feche o ChatGPT e abra o alternador novamente. O botão mostrará **Salvar login**; clique nele para guardar a autenticação. Depois, o botão mostrará **Login salvo**.
6. Para adicionar uma conta, clique em **Adicionar conta**, digite um nome e confirme. O novo botão fica selecionado para configurar o primeiro acesso. Abra o ChatGPT pelo atalho habitual e siga as mesmas etapas de login e salvamento; não precisa executar o instalador novamente.

O seletor começa com **Trabalho** e **Pessoal**. Se já existia o perfil **Trabalho 2**, ele será mantido ao criar a nova lista. Contas adicionais ficam disponíveis nos próximos usos do alternador; não é preciso executar novamente o instalador para cadastrá-las.

Se duas contas produzirem o mesmo `auth.json`, o alternador guarda a cópia duplicada em quarentena em vez de tratá-la como uma credencial diferente.

## Proteção do estado local

Antes da troca, o alternador verifica o tamanho de `.codex-global-state.json` e do backup `.bak`, além de procurar arquivos temporários relacionados. Se algum deles tiver 50 MB ou mais, ou se houver temporários, a troca é bloqueada e o seletor oferece executar `codex-doctor.ps1 -Fix`.

O doctor faz uma cópia de segurança e coloca os arquivos identificados em quarentena. A correção pode redefinir a organização de projetos, abas e itens fixados e fecha o ChatGPT à força. Nada disso ocorre sem você confirmar.

## Instalação

Use Windows 10/11, o app ChatGPT instalado pela Microsoft Store, Windows PowerShell 5.1 ou mais recente e Git. Antes de instalar, feche o ChatGPT e faça cópias de `%USERPROFILE%\.codex` e `%LOCALAPPDATA%\CodexProfiles`. Se você já usou o modo de perfis paralelos, faça também uma cópia de `%LOCALAPPDATA%\CodexParallelDesktop`.

Clone o repositório e crie os atalhos:

```powershell
git clone https://github.com/PndKlzr/codex-account-switcher-windows.git
cd codex-account-switcher-windows
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\windows\Install-CodexDesktopProfiles.ps1 -CreateDesktopShortcuts -CreateStartMenuShortcuts
```

O instalador cria **Codex Alternar Conta** na Área de Trabalho e em **Menu Iniciar → Codex Profiles**. Ele deixa o atalho normal do ChatGPT intacto.

## Limites conhecidos

- Este alternador não sincroniza dados pela nuvem; o que aparece em cada conta depende do comportamento do app desktop. Não compartilhe `%USERPROFILE%\.codex` entre usuários do Windows ou computadores: a pasta pode conter configuração, autenticação, sessões e outros dados privados.

## Atualizações

Para atualizar os scripts, entre na pasta do repositório, baixe as alterações do GitHub e execute novamente o instalador para atualizar os atalhos:

```powershell
git pull
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\windows\Install-CodexDesktopProfiles.ps1 -CreateDesktopShortcuts -CreateStartMenuShortcuts
```

Para cadastrar uma conta adicional, use **Adicionar conta** dentro do alternador; não é necessário reinstalar.

## Licença

O projeto usa a licença MIT; consulte [LICENSE](LICENSE).

## Referências

- [Variáveis de ambiente do Codex](https://learn.chatgpt.com/docs/config-file/environment-variables) — documenta que `CODEX_HOME` inclui configuração e autenticação; não garante o uso de `CODEX_SQLITE_HOME` pelo app desktop.
- [Autenticação do Codex](https://learn.chatgpt.com/docs/auth)
- [App desktop no Windows](https://learn.chatgpt.com/docs/windows/windows-app)

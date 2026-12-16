# Codex Account Switcher for Windows

Alterna contas do aplicativo oficial ChatGPT para Windows mantendo uma única instalação e o armazenamento local habitual. Cada conta salva sua autenticação separadamente; o alternador instala uma credencial por vez em `%USERPROFILE%\.codex\auth.json` e abre o ChatGPT oficial.

## O que é compartilhado

- A lista e os nomes das contas ficam em `%LOCALAPPDATA%\CodexProfiles\accounts.json`.
- Cada autenticação salva fica em `%LOCALAPPDATA%\CodexProfiles\<conta>\auth.json`.
- O app continua usando `%USERPROFILE%\.codex` e seus dados locais habituais. O alternador não copia, sincroniza ou reorganiza chats, projetos, sessões ou bancos SQLite.
- O alternador não define `CODEX_HOME` nem `CODEX_SQLITE_HOME`. A documentação de `CODEX_SQLITE_HOME` descreve estado do CLI/app-server; isso não comprova que o aplicativo Desktop use a variável.
- Nada é sincronizado entre contas pela nuvem por ação deste projeto. A organização que aparece no app depende do próprio ChatGPT Desktop.

## Instalar ou atualizar

Requisitos: Windows 10/11 e o aplicativo ChatGPT instalado pela Microsoft Store. O Windows PowerShell 5.1 já faz parte do Windows.

1. Baixe o ZIP da versão desejada e extraia a pasta inteira.
2. Abra a pasta extraída e clique duas vezes em `Instalar.cmd`.
3. Para usar o aplicativo, abra o atalho **Codex Alternar Conta** na Área de Trabalho ou no Menu Iniciar.

O instalador copia os arquivos internos para `%LOCALAPPDATA%\CodexProfiles\app` e cria ou atualiza os atalhos. A lista de contas e as autenticações ficam fora da pasta do programa e são preservadas durante a atualização. No uso diário, o atalho inicia o seletor por meio do Windows Script Host, sem uma janela de console aparente.

Não execute diretamente os scripts internos. Para a preparação de uma homologação local com backup verificado e rollback, siga o [procedimento de homologação](docs/Homologacao-Local.md). A estrutura planejada do ZIP está descrita em [Distribuicao-ZIP.md](docs/Distribuicao-ZIP.md).

## Usar

1. Abra **Codex Alternar Conta**. O seletor WPF apresenta as contas como linhas compactas no tema grafite; clique na linha para alternar.
2. Se o ChatGPT estiver aberto, confirme no popover junto à conta que pode fechá-lo. O fechamento é acompanhado sem congelar o seletor; após 20 segundos, encerrar à força exige outra confirmação. O alternador não consegue detectar com segurança tarefas ou agentes ativos. Se a conta de origem não estiver confirmada, escolha manualmente qual está aberta para associar a autenticação atual.
3. A autenticação salva é instalada de forma transacional e o app oficial é iniciado. Confira a conta mostrada no app e confirme na pergunta do alternador; essa confirmação explícita é o que marca **Identidade confirmada**. Nenhuma identidade é inferida de nomes, caminhos ou igualdade de arquivos.
4. Para uma conta sem login salvo, o app abre sem credenciais. Entre na conta desejada; depois use **Gerenciar contas → [conta] → Salvar login atual** e confirme visualmente qual conta está aberta.
5. **Adicionar conta** fica na tela principal. Em **Gerenciar contas**, clique em uma linha para abrir as ações; use **Renomear**, **Refazer login** e **Remover conta**. Refazer login e remover preservam a autenticação anterior em quarentena local protegida em `auth-swap\quarantine`.

## Levar contas para outro computador

Em **Gerenciar contas**, use **Exportar contas** para criar um pacote `.codexaccounts`; a proteção por senha vem ativada e é possível marcar uma, várias ou todas as contas com login salvo. Desativá-la exige uma confirmação adicional e gera um arquivo que expõe as credenciais a qualquer pessoa com acesso ao arquivo. Na importação, o formato é identificado automaticamente e só há pedido de senha para pacotes protegidos. Se o nome já existir, uma conta sem login salvo pode ser preenchida. Para uma conta autenticada, a interface oferece substituir explicitamente, importar com outro nome ou ignorar. A importação não troca a conta ativa.

O pacote contém credenciais reutilizáveis. Use uma senha longa e única, transfira o pacote por um meio privado e guarde a senha separadamente. Não exporte contas corporativas se a política da organização proibir a transferência; a ferramenta não consegue inferir essa política. A validade dos tokens não é garantida; cópias usadas em mais de um computador podem expirar ou entrar em conflito. Veja o [guia de contas portáteis](docs/Contas-Portateis.md) antes de usar.

Os estados **Login salvo**, **Autenticação preparada**, **App iniciado · confirmar identidade** e **Identidade confirmada** são distintos. `active-profile.txt`, nomes de arquivo e igualdade de credenciais não são usados para inferir a identidade da conta. A confirmação depende da pessoa conferir a conta visível no aplicativo.

## Recuperação, concorrência e privacidade

- Uma única trava local serializa o alternador, o modo de perfis paralelos legado e suas operações de conta.
- A troca grava um diário, usa arquivo temporário, mantém cópia de recuperação e restaura o estado anterior se a operação for interrompida.
- O instalador prepara e verifica um pacote completo em uma pasta temporária antes de trocar a instalação. Um diário permite restaurar a versão anterior se a promoção for interrompida.
- Arquivos de autenticação, backups, quarentenas, arquivos temporários e diários são excluídos do Git. Os arquivos de autenticação recebem permissões locais restritas ao usuário atual, SYSTEM e Administradores.
- A troca não criptografa os arquivos. Proteja sua conta Windows e os backups do perfil.
- A confirmação antes de fechar o app é necessária porque o alternador não dispõe de um sinal confiável para saber se há agentes ou tarefas em execução.

## Identidade do App Server e limites

O método oficial `account/read` aceita `refreshToken: false`. Ele está presente no schema do Codex CLI 0.173.0 verificado durante esta rodada e respondeu sem login quando foi executado com diretório sintético vazio. Isso confirma somente a disponibilidade no runtime do CLI testado; não demonstra que o Desktop embute o mesmo runtime ou que a identidade retornada represente a sessão visível do aplicativo. Por isso, esta versão não usa `account/read` para confirmar a conta do Desktop e não lê nem manipula autenticações reais em testes.

Referências oficiais:

- [Protocolo do Codex App Server](https://learn.chatgpt.com/docs/app-server)
- [Autenticação do Codex](https://learn.chatgpt.com/docs/auth)
- [Variáveis de ambiente do Codex](https://learn.chatgpt.com/docs/config-file/environment-variables)
- [Aplicativo Codex no Windows](https://learn.chatgpt.com/docs/app/windows)

## Modo de perfis paralelos legado

O fluxo antigo de perfis paralelos continua separado nos scripts `New-CodexDesktopProfile.ps1` e `Start-CodexDesktopProfile.ps1`. Ele cria pastas de dados isoladas e tem comportamento diferente do alternador principal. O uso de `CODEX_SQLITE_HOME` no Desktop não é garantido; use o modo legado apenas se precisar das pastas separadas, uma instância de cada vez. A trava compartilhada impede uma troca de autenticação enquanto esse launcher legado mantém o estado ocupado.

## Testes locais

Os testes usam arquivos de autenticação sintéticos e diretórios temporários. Além de substituição e recuperação, estado de identidade, mutex entre processos, gerenciamento, instalação independente do checkout, resolução do identificador da Store, exclusões do Git, codificação UTF-8 BOM e análise pelo PowerShell 5.1, a suíte abre a janela WPF e aciona seus controles para cobrir cadastro, validação, renomeação, salvamento, alternância preparada, remoção, cancelamentos e fechamento assíncrono simulado. O modo de teste redireciona toda a autenticação para uma pasta temporária e não inicia o ChatGPT.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\AccountSwitcher.Tests.ps1
```

## Licença

MIT. Consulte [LICENSE](LICENSE).

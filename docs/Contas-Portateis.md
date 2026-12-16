# Exportar e importar contas entre computadores

O Account Switcher pode criar um arquivo `.codexaccounts` para transportar as contas que você escolher ou restaurá-las depois de reinstalar o Windows. O pacote inclui somente o nome e o `auth.json` de cada conta selecionada; não leva chats, sessões, projetos, worktrees, configurações, plugins ou caches.

## Exportar

1. No computador de origem, abra **Codex Alternar Conta → Gerenciar contas → Exportar contas**.
2. Marque uma, várias ou **Todas** as contas com login salvo.
3. A proteção por senha vem ativada. Digite e confirme uma senha longa, com pelo menos 12 caracteres.
4. Salve o arquivo `.codexaccounts` em um local que você controle.

É possível desativar a proteção. Nesse caso, o aplicativo apresenta um aviso separado e exige confirmação explícita antes de criar o arquivo. O pacote sem senha contém autenticações em formato recuperável por qualquer pessoa com acesso ao arquivo; use essa opção somente em um meio privado e se a política da organização permitir. Se a política corporativa proibir exportar ou transportar credenciais, não exporte a conta, mesmo que a interface ofereça a opção.

O aplicativo não grava essa senha nem a inclui em argumentos, logs ou arquivos temporários. Se a conta pertence a um workspace gerenciado, confira com o administrador se a exportação e o uso em outro computador são permitidos.

## Importar

1. Instale ou atualize o Account Switcher no computador de destino.
2. Abra **Gerenciar contas → Importar contas** e selecione o arquivo. O aplicativo identifica o formato e solicita senha apenas para pacotes protegidos.
3. Confira a lista autenticada de contas e marque quais deseja importar.
4. Se o nome já existir, escolha o que fazer. Uma conta sem login salvo pode ser preenchida. Para uma conta com login salvo, escolha **Substituir**, **Importar com outro nome** ou **Ignorar**. A autenticação só é trocada após a escolha explícita de substituir.
5. Depois da importação, alterne para a conta e confira a identidade mostrada pelo ChatGPT Desktop.

A importação valida formato, versão, senha, integridade e os `auth.json` antes de escrever. Ela cria credenciais locais com ACL restrita, não altera a autenticação atualmente ativa e não abre o ChatGPT. Um diário local recupera a operação se ela for interrompida.

## Proteja o arquivo e a senha

O arquivo protegido contém credenciais reutilizáveis de alto impacto. A versão 1 usa PBKDF2-HMAC-SHA-256 com 600.000 iterações para derivar chaves separadas de AES-256-CBC e HMAC-SHA-256; a tag é conferida antes da descriptografia. Salt e IV são aleatórios. O formato é portável entre computadores Windows e não usa DPAPI ou uma chave específica da máquina. O formato sem senha tem marcador próprio e não é usado como alternativa quando validação, senha ou descriptografia de um pacote protegido falha.

- Use uma senha única, longa e difícil de adivinhar. A senha não pode ser recuperada.
- Transporte o arquivo por um meio aprovado e controlado por você. Evite pastas públicas, compartilhadas ou sincronizadas, salvo se a política da sua organização permitir.
- Envie ou guarde a senha separadamente do arquivo.
- Apague as cópias do pacote quando não precisar mais delas, usando os controles de armazenamento do local em que foram guardadas.
- Verifique as regras do administrador antes de copiar autenticações de contas gerenciadas.

Copiar uma autenticação não garante que ela continue válida. Tokens podem expirar, ser revogados ou exigir novo login; o Account Switcher não renova tokens por conta própria. Usar cópias da mesma autenticação em vários computadores pode causar conflito ou invalidação. Se o Codex pedir login, entre novamente no computador de destino e salve a conta pelo fluxo habitual do alternador.

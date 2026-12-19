# Segurança dos seus dados

O app grava nas suas notas, então ele é cuidadoso, mas ainda é um **protótipo**. Trabalhe numa cópia.

## A trava do iCloud
O Obsidian guarda os vaults do iCloud em `~/Library/Mobile Documents/`. O app **recusa abrir qualquer pasta dentro dela**, ou acima dela, ignorando maiúsculas e links simbólicos. Isso é proposital: a versão atual ainda não foi aprovada para o seu vault de verdade.

Na prática: para usar o app com um vault do iCloud, **copie o vault** para outra pasta (por exemplo `~/Documents/vault-copia`) e aponte o app para ela. O que você edita na cópia **não volta** sozinho para o vault original.

Dica: faça a cópia com `rsync -a` e inicie um git local nela. Assim `git diff` mostra exatamente o que o app mudou, e `git checkout .` desfaz tudo. **Não envie essa cópia a nenhum servidor** se ela tiver conteúdo privado.

## O que o app faz para proteger as notas
- **Só grava quando você age.** Nada de migração ou correção em segundo plano.
- **Gravação atômica:** escreve num arquivo temporário e troca de uma vez.
- **Conferência antes de salvar:** se o arquivo mudou no disco, pergunta (manter a sua, manter a do disco ou salvar como cópia). Se você sair sem decidir, a sua versão vira `Nome (conflito AAAA-MM-DD).md`; nada se perde.
- **YAML cirúrgico:** mudar uma propriedade troca só a linha dela.
- **Histórico local de 30 dias** em `~/Library/Application Support/CortexOS/historico/`, com restauração em Arquivo › Histórico da nota. Se não der para guardar a versão anterior, a nota não é gravada.
- **Áreas protegidas:** `.obsidian/`, `3. Recursos/Templates/`, `4. Arquivo/` e `.base` nunca são gravados.
- **Apagar** move para a `.trash/` do vault, com confirmação.
- **Sem rede, sem telemetria.** O índice e o histórico ficam só no seu Mac.

## Limites conhecidos
- Não é assinado nem notarizado.
- Sem seletor de pasta e sem configurar os nomes das pastas do vault.
- A coordenação com o iCloud foi simulada em testes e testada à mão numa pasta própria; conflitos reais entre aparelhos têm pouca cobertura.

Achou uma falha que possa corromper notas? Veja [SECURITY.md](../SECURITY.md).

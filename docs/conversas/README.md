# Conversas (backup literal)

O repositório é o backup. Toda conversa com o Luiz que rendeu trabalho neste projeto
é exportada **literal** para cá — texto das mensagens, sem paráfrase.

## Regra

Antes de fechar o dia (ou antes de commitar trabalho), rode:

```sh
python3 scripts/export-conversas.py --today        # todas as de hoje
python3 scripts/export-conversas.py --thread <id> --title "Nome curto"
```

O script lê os rollouts em `~/.spike/sessions/` e escreve `docs/conversas/YYYY-MM-DD-Título.md`.
Uma conversa por arquivo; continuações da mesma thread são fundidas. Reescrever com
`--title` renomeia/corrige o arquivo daquela thread.

Depois: `git add docs/conversas && git commit -m "docs(conversas): <dia>" && git push`.

## Índice

| Arquivo | Thread |
|---|---|
| `2026-12-10-Gimbal.md` | `01a25f80-3398-7b61-8ecb-a3eac41f0af9` |
| `2026-12-11-Backup e monitor de toque.md` | `01a26443-8b68-7c20-8eb9-02d7e0ed489a` |
| `2026-12-11-Time Machine com servidor remoto.md` | `01a2647f-c823-7b73-9379-2d68be27b22a` |
| `2026-12-11-Handoff antes de formatar o Mac.md` | `01a26477-83eb-7350-b234-e6faeee87bc1` |
| `2026-12-11-Sonda inercial do Apple Watch.md` | `01a264de-614b-7fc2-84d1-f057d33b39bd` |
| `2026-12-11-Splash de build.md` | `01a26513-0633-7aa0-ac72-44a71791c3d5` |
| `2026-12-11-agents-md-instructions-for-users-luizinho-develo.md` | `01a2652e-79ca-7c32-9589-cb62f84b2e9a` |
| `2026-12-11-acho-que-eu-saquei-o-que-acontece-cara-o-ios-o-w.md` | `01a2650a-07ee-7153-984f-e67033f5041a` |

## Formato

Cabeçalho com thread id, cwd, origem e caminho do rollout. Depois, uma seção por
mensagem: `## AAAA-MM-DD HH:MM — Luiz|Spike|app`. `app` marca avisos automáticos do
app (fim de comando em background), que não são fala de ninguém.

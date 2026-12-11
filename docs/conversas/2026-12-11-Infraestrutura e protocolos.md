# Infraestrutura e protocolos — 2026-12-11

- thread: `01a26717-7f99-7ce1-acef-1efc08a8788f`
- cwd: `/Users/luizinho/Developer/SmartiumTools`
- origem: spike_macos
- fonte: `/Users/luizinho/.spike/sessions/2026/12/11/rollout-2026-12-11T18-52-03-01a26717-7f99-7ce1-acef-1efc08a8788f.jsonl`

Transcrição literal. Avisos automáticos do app aparecem com a etiqueta [app].

## 2026-12-11 18:52 — Luiz

# AGENTS.md instructions for /Users/luizinho/Developer/SmartiumTools

<INSTRUCTIONS>
# Instruções do repositório

## Projeto e limites de compilação

- A fonte de verdade é `SmartiumTools.xcodeproj/project.xcproj`: formato JSON-like com vírgulas finais, não `project.pbxproj`. README e CLAUDE.md têm versões/caminhos antigos; confira configuração e membership no projeto antes de segui-los.
- `SmartiumTools/` compila no app **e na extensão** por padrão. Um arquivo novo exclusivo do app exige entrada em `membership-exceptions` da extensão ou proteção integral com `#if SMARTIUM_APP`. Não copie listas de exclusão da documentação.
- `Shared/` (tokens, fontes, snapshots e modelos de transporte Watch) pertence aos três targets: app, `SmartiumWidgetsExtension` e `SmartiumWatch`. Não introduza dependências exclusivas de iOS/macOS ali. `SmartiumWidgets/` e `SmartiumWatch/` pertencem somente aos respectivos targets.
- Entrada do app: `SmartiumTools/SmartiumToolsApp.swift` → `ContentView.swift`; entrada Watch: `SmartiumWatch/SmartiumWatchApp.swift`. Estado/intents/Live Activities ficam em `SmartiumTools/SmartiumCapabilities/`; tipos de snapshot compartilhados ficam em `Shared/StSharedSnapshots.swift`.
- Todos os targets usam isolamento padrão `MainActor` e approachable concurrency. Preserve `nonisolated`/`Sendable` nos modelos compartilhados e I/O coordenado fora da main thread. Proteja ActivityKit e AlarmKit com `canImport(...) && os(iOS)`.
- O app vincula `Libraries.dev` via SPM, com revisão em `SmartiumTools.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`. Orbes usam **fontes locais** em `SmartiumTools/ThinkingOrbsKit/`, também compiladas na extensão; não adicione `import ThinkingOrbsKit` do pacote remoto.

## Compilar e validar

- Ambiente atual: Xcode **27.3** (`xcodebuild -version`); deployment targets iOS/macOS/watchOS **27.2**. Não confunda versão do Xcode com deployment target.
- Execute a validação no **iPhone físico**, não adote simulador como padrão. Assinatura precisa de equipe com acesso aos containers existentes. O app compila/embute a extensão; a dependência e o embedding do Watch existem **somente no iOS**. Mudanças em `Shared/` exigem verificar os três targets (um build macOS não verifica Watch).
- Builds de **iOS/Watch para aparelho vão sempre em Release** (o download de símbolos do watchOS não funciona em Debug; sem debugger). O projeto tem configuração padrão Release; só o build de desenvolvimento para o Mac usa `-configuration Debug`.

```sh
xcrun devicectl list devices
xcodebuild -project SmartiumTools.xcodeproj -scheme SmartiumTools -configuration Release -destination 'id=<UDID>' build
xcodebuild -project SmartiumTools.xcodeproj -scheme SmartiumTools -configuration Debug -destination 'platform=macOS' build
# Compila App Release, instala e abre no iPhone desbloqueado; --console é opcional.
scripts/run_iphone_device.sh <UDID> --console
```

- O script usa `-allowProvisioningUpdates` e o DerivedData configurado no Xcode. `App Release` e `SmartiumTools` executam o app; `SmartiumWatch` executa o Watch; `Widget Debug`/`Widget Release` executam a extensão via SpringBoard, não o app.
- MCP Xcode: se faltar aprovação, use `XcodeOpenWorkspace` com o caminho absoluto do `.xcodeproj`; listar workspaces não solicita a autorização. Descubra o workspace/destino ativo, não reutilize identificadores de outra sessão.
- Não há target de testes, formatter/linter ou vetores golden locais. Não trate `xcodebuild test` ou paridade TypeScript como aprovados. Relate separadamente build, execução e validação visual; para UI, obtenha captura ou confirmação no aparelho.

## VISCA (dentro de Desautomação, só no Mac)

- O Mac é uma **entrada VISCA over IP** para o gimbal: `VISCAServer.swift` escuta UDP `:52381` com o cabeçalho Sony de 8 bytes. Aceita pan/tilt drive, Stop, presets e inquéritos de posição; só pan, tilt e velocidade (zoom/foco/exposição são ignorados) e repassa ao gimbal por Bluetooth (`GimbalModel.applyPTZ`).
- Não é ferramenta/aba: o card fica em `GimbalView.swift` (liga/desliga, endereço `IP:52381`, último comando). O servidor sobe junto com o app no Mac.
- Precisa de `com.apple.security.network.client`/`server` e `NSLocalNetworkUsageDescription`; a porta é fixa em 52381.
- O BLE re-tenta achar o gimbal a cada 3 s (se ele for ligado depois do app); o botão **Procurar de novo** reinicia a conexão do zero.
- Ao conectar, o servidor adota a posição atual do gimbal como ponto de partida dos movimentos contínuos.

## Splash de build (desenvolvimento)

- `scripts/generate-build-info.sh <SmartiumTools|SmartiumWatch>` roda antes de compilar nesses dois targets e grava `StBuildInfo.generated.swift` no target com commit, assunto, branch, sujeira, data/hora, versão e configuração. Os dois arquivos são **versionados**: commite-os junto de cada build que rodar.
- `Shared/StBuildSplash.swift` mostra essa identidade ao abrir o app (iPhone/Mac e Watch), em Debug e nas builds locais de Release (`SMARTIUM_BUILD_SPLASH`). No Watch não fecha sozinho: qualquer toque na tela passa.
- Não edite os `StBuildInfo.generated.swift` à mão; compile (ou rode o script) para atualizar.

## Contratos de estado

- Preserve `group.dev.smartium.tools` (app/extensão) e `iCloud.dev.smartium.tools` (app). `StLiveSurfaces` publica snapshots no App Group; Watch recebe esses dados por WatchConnectivity, não por acesso ao App Group.
- `ICloudSettings` mescla apenas as chaves de cada subsistema em `Documents/settings.json`: `saveAppSettings` grava `tabOrder`/`monitor`, `saveLimitimer` grava `limitimer`. Preserve chaves desconhecidas (exceto `obsoleteKeys`, hoje `appearance`) e cache em Application Support. Não substitua o documento por um encode dos ajustes; falhas de leitura devem impedir a gravação. Ajustes são relidos quando a cena fica ativa; campos Codable ausentes devem usar padrões compatíveis.
- AlarmKit **já está implementado**: `AlarmKitView` + `StTimerService` no iOS. macOS usa `MacTimer/` com notificações e menu bar; não tente usar AlarmKit no Mac. O timer ativo é por dispositivo, não sincronizado via iCloud.
- Watch é espelho **somente leitura** de voz/timer/monitor (`StWatchSync` → `StWatchStore`); só o pedido de estado “hello” volta ao iPhone. Preserve o limite de 30 s para contextos de amostras do Monitor e mensagens imediatas quando alcançável.
- Deep links: `smartium://tool/<id>`, registrados em `ICloudInfo.plist` e interpretados por `StToolDestination`/`ContentView`. Controles usam `OpenToolIntent` e pending tool no App Group.
- Live Activity do orbe: início/mudança de estado reiniciam os 5 s de destaque e movimento; mensagem/progresso não. Preserve Reduzir Movimento, cancelamento e expiração via `staleDate` sem depender de execução contínua em background.

## Orbes e interface

- `OrbSpec.swift` é gerado: não edite manualmente. `scripts/codegen-swift.ts`, `spec/orbs-spec.json` e `spec/orbs-golden.json` não estão disponíveis neste repo. Fórmulas locais devem preservar a transcrição TypeScript, constantes e precisão `Double`.
- Tokens reutilizáveis estão em `Shared/StTokens.swift`, não no antigo `DesignSystem/StTokens.swift`. Componentes do app ficam em `SmartiumTools/DesignSystem/`. A interface é em português e intencionalmente dark-only.
- `design/` contém backups manuais de handoffs; não os inclua em commits, mesmo aparecendo como untracked (não está no `.gitignore`).

## Conversas e backup

- O repositório é o backup. Toda conversa que rendeu trabalho é exportada **literal** para `docs/conversas/` com `python3 scripts/export-conversas.py --today` (ou `--thread <id> --title "Nome"`), e commitada. Ver `docs/conversas/README.md`.
- Não resuma a conversa no lugar do texto: o arquivo guarda as mensagens como foram escritas.

</INSTRUCTIONS><environment_context>
  <cwd>/Users/luizinho/Developer/SmartiumTools</cwd>
  <shell>zsh</shell>
  <current_date>2026-12-11</current_date>
  <timezone>America/Sao_Paulo</timezone>
  <filesystem><workspace_roots><root>/Users/luizinho/Developer/SmartiumTools</root></workspace_roots><permission_profile type="disabled"><file_system type="unrestricted" /></permission_profile></filesystem>
</environment_context>

## 2026-12-11 18:52 — Luiz

Tem um dever de casa para você. Tu vai me relacionar todos os protocolos e tecnologias que está sendo usada aí, tá? Desde cara, telnet, SSH, até NDA e a coisa mais moderna que tiver, tá? E se tu conseguir a logo de cada um, aí fudeu, aí tu brilha.

## 2026-12-11 18:53 — Luiz

Tipo, cara, é tecnologia audiovisual e de TI, tá? Não é React, CSS, essa porra não, tá? Eu digo, mas é infraestrutura.

## 2026-12-11 18:57 — Luiz

Tu tá de sacanagem. Tu meteu telnet mesmo, beijo. Porta 25. Tu tá de... Acho que só o Routert Cisco que usa isso ainda, cara.

## 2026-12-11 18:59 — Spike

Telnet é **23**, pai. **25 é SMTP**. 😄 Cisco até hoje, mas ali ele aparece só na linha do tempo como “não usado”.

O mapa está pronto: **[docs/infraestrutura-e-protocolos.html](/Users/luizinho/Developer/SmartiumTools/docs/infraestrutura-e-protocolos.html)**

33 tecnologias, 13 protocolos/enlaces, 4 trilhas (controle, pessoas, sistema e nuvem), portas/endpoints, camadas e o que ficou de fora. Com logos inline de Sony, Bluetooth, Apple, iCloud, GitHub, Xcode, Swift, Python, Bash, JSON, Markdown, NDI e Blackmagic. SwiftUI/Widgets ficaram fora do recorte, como você pediu.

Já está aberto no painel do Spike. Commit local: `cbd4a74`.

## 2026-12-11 19:01 — Luiz

Talvez:
- HLS (em BG)
- WebSocket
- DANTE (fazer Pesquisa)
- MIDI
- MQTT
- Matter

Certeza:
- ArtNET
- OSC
- RTMP
- SRT

## 2026-12-11 19:01 — Luiz

<turn_aborted>
The user interrupted the previous turn on purpose. Any running unified exec processes may still be running in the background. If any tools/commands were aborted, they may have partially executed.
</turn_aborted>

## 2026-12-11 19:02 — Luiz

Talvez:
- HLS (em BG)
- WebSocket
- DANTE (fazer Pesquisa)
- MIDI
- MQTT
- Matter
- ZigBee

Certeza:
- ArtNET
- OSC
- RTMP
- SRT

## 2026-12-11 19:02 — Luiz

No Roadmap

## 2026-12-11 19:04 — Spike

Sem roadmap: os 11 entram só como inventário, marcados **“fora do repo”**, separados entre os seus “talvez” e “certeza”.

Atualizei a página com HLS, WebSocket, Dante, MIDI, MQTT, Matter, Zigbee, Art-Net, OSC, RTMP e SRT — cada um com uma linha de onde vive. Dante pesquisado: mDNS/DNS-SD `5353`, PTP `319/320`, áudio UDP `4321/5004`, AES67 desde 2015 ([Audinate](https://support.getdante.com/hc/en-gb/articles/5508285534239-Which-network-ports-does-Dante-use)).

**[Ver o mapa atualizado](/Users/luizinho/Developer/SmartiumTools/docs/infraestrutura-e-protocolos.html)** — já aberto no painel. Commit `07d3710`.

## 2026-12-11 19:05 — Luiz

Update

Legado:
- DMX
- - RTMP
- - MIDI


Talvez:
- HLS (em BG)
- WebSocket
- DANTE (fazer Pesquisa)
- MQTT
- Matter
- ZigBee

Certeza:
- ArtNET
- OSC
- SRT

## 2026-12-11 19:05 — Spike

Atualizado conforme sua divisão:

- **Legado:** DMX, RTMP, MIDI
- **Talvez:** HLS, WebSocket, Dante, MQTT, Matter, Zigbee
- **Certeza:** Art-Net, OSC, SRT

DMX entrou como linha própria (512 canais / RS-485), e cada grupo tem cor e etiqueta separadas. Dante segue com a pesquisa da Audinate linkada na página.

**[Abrir o mapa](/Users/luizinho/Developer/SmartiumTools/docs/infraestrutura-e-protocolos.html)** — já no painel. Commit `e3b4b81`.

## 2026-12-11 19:06 — Luiz

O DMX virou Art-Net, né, cara? Porque caralho, RS485 é boste, né?

## 2026-12-11 19:06 — Spike

Virou por cima, não por baixo. **Art-Net** (e **sACN/E1.31**) é DMX512 encapsulado em UDP/Ethernet:

`console → switch → node → RS-485 → luminária`

O RS-485 continua no último trecho. O que morreu foi o par trançado atravessando o teatro inteiro.

E RS-485 não é bosta: é diferencial, 250 kbit/s, 512 canais, 300 m, 32 dispositivos. O problema é a topologia: daisy chain, terminação de 120 Ω, terra/isolação e um universo por par. Ethernet escala melhor, mas te cobra switch, IP, multicast e latência.

E não é só Art-Net: **sACN (E1.31)** é o padrão aberto da ESTA; Art-Net é da Artistic Licence. Ambos são “DMX over IP”.

Ajustei a nota na página. **[Abrir](/Users/luizinho/Developer/SmartiumTools/docs/infraestrutura-e-protocolos.html)** — commit `2f3d6eb`.

## 2026-12-11 19:07 — Luiz

Falando isso, meteu um cereal aí de legado também, cerealzão.

## 2026-12-11 19:07 — Spike

Serialzão, sim: DMX é RS-485 e MIDI é 31,25 kbit/s — os dois são serial. Mas o legado é o **barramento**, não o protocolo: o DMX continua vivo dentro do Art-Net/sACN.

E sACN não é legado, é o padrão aberto da ESTA (E1.31, UDP 5568). Art-Net é da Artistic Licence. Botei **sACN** na página também, em Certeza.

**[Abrir o mapa](/Users/luizinho/Developer/SmartiumTools/docs/infraestrutura-e-protocolos.html)** — commit `7af225f`.

## 2026-12-11 19:07 — Luiz

Legado:
- DMX
- - RTMP
- - MIDI
- - SERIAL  (Arduino/NodeMCU)


Talvez:
- HLS (em BG)
- WebSocket
- DANTE (fazer Pesquisa)
- MQTT
- Matter
- ZigBee

Certeza:
- ArtNET
- OSC
- SRT

## 2026-12-11 19:08 — Spike

Serial entrou em **Legado** como **UART**: TTL / RS-232 / RS-485, Arduino/NodeMCU.

Detalhe: DMX e MIDI são serial, mas o repo não tem UART — o gimbal é BLE e o VISCA é UDP.

**[Abrir o mapa](/Users/luizinho/Developer/SmartiumTools/docs/infraestrutura-e-protocolos.html)** — commit `c28eefc`.

## 2026-12-11 19:08 — Luiz

Uau, chinês e cara fizeram um DMX 512 de 1.024 canais, pô. Que é foda, bicho, para implementar sofrimento, cara.

## 2026-12-11 19:09 — Spike

DMX512 é **512 canais por universo**, não 1024. Os “1024 canais” dos controladores chineses são **dois universos**: duas saídas RS-485 ou dois universos via Art-Net/sACN.

O frame é `start code + 512 slots` = 513 bytes a 250 kbit/s, ~44 Hz. Implementar o byte é fácil; o sofrimento é break/MAB, timing, transceiver RS-485, terminação de 120 Ω, isolamento, merge HTP/LTP, patch e gestão de universos. Não existe DMX512 de 1024 canais num par trançado só.

Ajustei a nota na página: **1024 = 2 universos**. **[Abrir](/Users/luizinho/Developer/SmartiumTools/docs/infraestrutura-e-protocolos.html)** — commit `bbb6fbc`.

## 2026-12-11 19:10 — Luiz

<image name=[Image #1] path="/Users/luizinho/Library/Application Support/Spike/Attachments/2145BB70-4CEC-4CEE-9DE7-11B02F66EF54/Image.heic">image content omitted because it could not be processed</image>

## 2026-12-11 19:11 — Luiz

Aqui na bancada

## 2026-12-11 19:11 — Spike

Bancada clássica: **NodeMCU ESP8266 + OLED SSD1306 I2C + dois MAX485**. Se cada MAX485 é um universo, aí está o seu 2×512 = 1024.

O sofrimento é o ESP8266 ter **um UART só**: dois DMX simultâneos exigem bit-bang com timing na unha ou um ESP32 (3 UARTs). E se esses MAX485 são os de 5 V, cuidado com o `RO` indo 5 V direto no ESP8266 — divisor ou level shifter.

Para TX: `DE`/`RE` em transmissão, A/B no terminal e **120 Ω só nas pontas** (se o módulo já tem termination onboard, não duplique). Se quiser, te passo o checklist de pinos e terminação.

## 2026-12-11 19:11 — Luiz

Conseguem entender aí? Porque é muita informação, né?

## 2026-12-11 19:11 — Spike

Entendi o conjunto, não cada fio. Dá para separar em três blocos: **NodeMCU ESP8266**, **OLED SSD1306 I2C** e **dois MAX485** (dois universos ou um TX + um RX). O que não fecha é o mapa `GPIO → DI/DE/RE/RO` e se os dois módulos são transmissão, porque os duponts cobrem as labels e o OLED está apagado.

Se a pergunta for sobre a página: ela é densa de propósito, mas está em camadas — não precisa ler tudo de uma vez. Se quiser, faço um resumo de uma tela.

Manda uma foto de frente dos pinos do NodeMCU que eu fecho o pinout.

## 2026-12-11 19:11 — Luiz

Aí, cara, porra, às vezes tem que multiplexar, entendeu?

## 2026-12-11 19:12 — Spike

Exato. Com um UART só, ou você bit-banga os dois, ou **multiplexa o TX**: um 74HC4052/4053 (ou buffers com OE) alternando entre os MAX485, com `DE` ligado só no universo ativo.

O custo: um frame DMX de 513 bytes a 250 kbit/s leva ~20,5 ms; alternando dois universos, cada um cai para ~22 Hz. Para LED tudo bem; para moving light já aperta. E se os dois forem na mesma linha A/B, só um driver habilitado por vez — se são universos separados, melhor duas linhas.

ESP32 com 3 UARTs é o caminho sem sofrimento.

## 2026-12-11 19:13 — Luiz

Mas cara, isso daí é o resto do material de uma instalação que eu fiz, cara, que eu meti nesse ESP aí, 1024 canais, essa telinha OLED, ainda um WebSocket, E ainda aquele Captive Porta;

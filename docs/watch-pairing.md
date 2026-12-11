# Parear o Apple Watch com o Xcode

## Por que o iPhone entra no meio

O Watch não pareia com o Mac. Ele pareia com o iPhone, e o Xcode usa o iPhone como
ponte (CoreDevice). Quando o iPhone está ligado com estado antigo de pareamento de
desenvolvedor, o pedido do Watch pode morrer nele: o Device Hub fica em
“Waiting to pair” e nenhum PIN aparece.

## Quando desligar o iPhone

Só nesse caso: Device Hub em “Waiting to pair” sem PIN, mesmo com Modo Desenvolvedor
ligado no Watch e no iPhone.

Desligar o iPhone **por completo** (não é Bluetooth) faz o Watch falar direto com o
Mac por Wi-Fi. Aí o desafio chega e o PIN aparece. Depois de pareado, pode religar o
iPhone; o pareamento continua.

## Ordem

1. iPhone no Modo Desenvolvedor e conectado ao Mac (USB ou rede).
2. Device Hub > **+** > Pair Nearby Device; deixa a janela aberta.
3. Watch: Ajustes > Privacidade e Segurança > Modo Desenvolvedor >
   **Pair with Macintosh**.
4. Se ficar sem PIN: desliga o iPhone inteiro e toca em **Pair with Macintosh** de novo.
5. O PIN de 6 dígitos aparece no Mac; digita no Watch.
6. Espera o preparo terminar e religa o iPhone.
7. Confere: `xcrun devicectl list devices` deve listar o Watch.

## Observações

- As entradas repetidas “Pair with Macintosh” são o mesmo Mac anunciando por caminhos
  diferentes; qualquer uma serve.
- Desligar só o Bluetooth do iPhone é um workaround mais fraco; o desligamento
  completo é o que resolve o caso sem PIN.
- Depois de pareado, não precisa repetir o desligamento a cada build.

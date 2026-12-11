# Time Machine com servidor remoto — 2026-12-11

- thread: `01a2647f-c823-7b73-9379-2d68be27b22a`
- cwd: `/Users/luizinho`
- origem: spike_macos
- fonte: `/Users/luizinho/.spike/sessions/2026/12/11/rollout-2026-12-11T06-47-05-01a2647f-c823-7b73-9379-2d68be27b22a.jsonl`

Transcrição literal. Avisos automáticos do app aparecem com a etiqueta [app].

## 2026-12-11 06:47 — Luiz

Cara, como é que eu faço para usar o Time Machine com um servidor remoto? Antigamente eu usava uma `Sparse package image`, montava ela e usava, mas isso parou de funcionar. Não, mas não faz, não. Me explica como fazer.

## 2026-12-11 06:48 — Spike

Resumindo: **não é mais montar sparsebundle**. No macOS 26/27 o Time Machine só aceita destino de rede via **SMB**, e ele mesmo cria/gerencia o `Mac.sparsebundle` na share. Imagem criada à mão deixou de servir (mudou a estrutura interna no Tahoe) e o AFP foi removido de vez — no teu 27.3 o `mount_afp` nem existe mais, só `mount_smbfs`.

**Se o servidor for outro Mac**
Sistema > Geral > Compartilhamento > Compartilhamento de Arquivos → pasta → Opções Avançadas > “Compartilhar como destino de backup do Time Machine”. No teu Mac: Ajustes > Geral > Time Machine > Adicionar disco.

**Se for NAS**
Liga o suporte a Time Machine na share e usa SMB (nunca AFP).

**Se for Linux (teu Ubuntu/Pi)**
Samba com `vfs_fruit`, porque o TM exige xattrs e locking POSIX. Mínimo no `smb.conf`:

```ini
[global]
   server min protocol = SMB3_00

[TimeMachine]
   path = /srv/timemachine
   browseable = yes
   read only = no
   valid users = luizinho
   vfs objects = fruit streams_xattr
   fruit:metadata = stream
   fruit:model = MacSamba
   fruit:posix_rename = yes
   fruit:veto_appledouble = no
   fruit:wipe_intentionally_left_blank_rfork = yes
   fruit:delete_empty_adfiles = yes
   fruit:time machine = yes
```

Cria o usuário (`sudo smbpasswd -a luizinho`), dá `chown` na pasta e reinicia:

```bash
sudo testparm && sudo systemctl restart smbd
```

Pra share aparecer sozinha no painel do Time Machine, anuncia no Avahi em `/etc/avahi/services/timemachine.service`:

```xml
<service-group>
  <name replace-wildcards="yes">%h</name>
  <service>
    <type>_adisk._tcp</type>
    <port>9</port>
    <txt-record>sys=waMa=0,adVF=0x100</txt-record>
    <txt-record>dk0=adVN=TimeMachine,adVF=0x82</txt-record>
  </service>
</service-group>
```

(`adVN` = nome da share.) `sudo systemctl restart avahi-daemon`.

No Mac, o mais direto:

```bash
sudo tmutil setdestination -a smb://luizinho@192.168.2.3/TimeMachine
tmutil destinationinfo
```

Se pedir senha, monta a share antes no Finder com “Conectar ao servidor” pra credencial ir pro Keychain.

**Regras que importam**
- Share dedicada, sem quota de usuário, com 2–3x o tamanho dos dados.
- Não monta o `.sparsebundle` à mão; deixa o TM montar.
- NFS, SFTP e sshfs não são suportados — só SMB.
- Fora da rede, só via VPN (Tailscale/WireGuard). Funciona, mas o backup inicial arrasta e o TM não gosta de latência; pra VPS, Arq/restic é mais sensato.

Fontes: [ComputingForGeeks — testado no macOS 27.2 com Samba 4.19](https://computingforgeeks.com/time-machine-smb-nas-macos/), [ilia.ae — por que o sparsebundle manual quebrou no Tahoe](https://ilia.ae/en/blog/digital/macos-time-machine-samba-nas/).

## 2026-12-11 06:50 — Luiz

Cara, o que eu preciso fazer é montar essa imagem, tipo no Google Drive, entendeu? Pra no Google Drive.

## 2026-12-11 06:53 — Spike

Ah, entendi: a imagem mora no Google Drive e você monta ela no Mac. Quem monta é o macOS; o Drive só guarda o `.sparsebundle`. O Drive já está montado aqui em `~/Library/CloudStorage/GoogleDrive-luizzinho@gmail.com/Meu Drive`.

**Montar a que já existe**
```bash
IMG="$HOME/Library/CloudStorage/GoogleDrive-luizzinho@gmail.com/Meu Drive/TimeMachine/Mac.sparsebundle"
hdiutil attach "$IMG"
```
Ajusta o nome/caminho. Se estiver online-only, o Drive baixa as bandas na hora; se travar, marca a pasta como **Disponível offline** (botão direito) ou copia a imagem pro SSD local. Se for `.sparseimage` (arquivo único), baixa o arquivo inteiro.

**Criar uma nova**
```bash
mkdir -p "$HOME/Library/CloudStorage/GoogleDrive-luizzinho@gmail.com/Meu Drive/TimeMachine"
hdiutil create -type SPARSEBUNDLE -fs APFS -size 2t -band-size 128m \
  -volname TM "$HOME/Library/CloudStorage/GoogleDrive-luizzinho@gmail.com/Meu Drive/TimeMachine/Mac.sparsebundle"
hdiutil attach "$HOME/Library/CloudStorage/GoogleDrive-luizzinho@gmail.com/Meu Drive/TimeMachine/Mac.sparsebundle"
```
Bandas de 128 MB = menos arquivos pro Drive. Ajusta `2t` pro teu plano.

**Apontar o Time Machine**
```bash
sudo tmutil setdestination -a /Volumes/TM
tmutil destinationinfo
sudo tmutil startbackup --block
```

**Mas no teu caso**
- Aqui o disco está com 16 GB livres e o backup inicial é ~187 GB. Pinar a imagem não cabe; o Drive vai subir banda enquanto o TM escreve. Se o upload não acompanhar, falha.
- Google Drive é File Provider por baixo, não volume SMB: locking/fsync não são garantidos; streaming evicta bandas. Corrupção é risco real.
- No 26/27 o TM quebrou a imagem manual: passa no `setdestination`, mas o thinning falha (`TMStructureErrorDomain Code=7`) e a imagem cresce até encher o Drive.
- O Drive limita 750 GB de upload por dia.

**O que não quebra**
- Google Drive como destino: **Arq** (pago) ou **restic + rclone** (grátis). Backup direto, cifrado, sem imagem.
- Time Machine no Drive: **gateway SMB** (NAS ou Pi com Samba + rclone); o TM cria o sparsebundle via SMB, que é o que o 27 aceita.

Se for só montar pra pegar arquivos, para no `hdiutil attach`.

Fontes: [ilia.ae — imagem manual quebrou no Tahoe](https://ilia.ae/en/blog/digital/macos-time-machine-samba-nas/), [Google Drive — streaming/File Provider](https://support.google.com/drive/answer/16631477?hl=en), [limites de upload do Drive](https://knowledge.workspace.google.com/admin/drive/storage-and-upload-limits-for-google-workspace), [restic + rclone no Mac](https://kjune.com/posts/26/2026-08-10-backup-with-restic-and-rclone/).

## 2026-12-11 06:53 — Luiz

Vou instalar o Google Drive aqui e deixar a unidade dele funcionando.

## 2026-12-11 06:53 — Spike

Já está de pé aqui: o app está rodando e a unidade apareceu em `~/Library/CloudStorage/GoogleDrive-luizzinho@gmail.com/Meu Drive` (File Provider, modo streaming). Quando a pasta abrir normal no Finder, me avisa.

O próximo teste é `hdiutil attach` na imagem. Se ela estiver online-only, o Drive baixa as bandas na hora — e com os 16 GB livres, não dá pra pinar imagem grande.

## 2026-12-11 06:53 — Luiz

Cheio de espaco sem usar...

## 2026-12-11 06:53 — Spike

Com 4,92 TB livres, o Drive não é o limite. Mesmo com o backup inicial de ~187 GB, você fica em ~265 GB de 5 TB. Dá pra criar uma imagem de 2 TB com bandas de 128 MB e usar em streaming numa boa.

O gargalo continua sendo o SSD de 16 GB (cache do File Provider) e a velocidade de upload. E o bug de thinning do 26/27 continua: a imagem só cresce, então os 5 TB são folga, não solução. Se quiser usar esse espaço de forma estável, restic+rclone ou Arq resolve melhor que a imagem.

Só não esquece: o Google Drive precisa ficar aberto e logado; se ele cair, `/Volumes/TM` desmonta e o Time Machine falha. Quando a unidade estiver ok, me fala que eu crio/monto a imagem de 2 TB.

## 2026-12-11 06:59 — Luiz

Não vou sincronizar nada além dessa unidade.*[imagem: /Users/luizinho/Library/Application Support/Spike/Attachments/95E9E0A5-F785-4CEA-B06B-8FFCCBA18C93/Image.png]**[imagem: /Users/luizinho/Library/Application Support/Spike/Attachments/2503BC0E-0FA0-4F12-87C1-5A97AA8AC454/Image.png]*

## 2026-12-11 07:00 — Spike

Montei a imagem: `Meu Drive/TimeMachine/Mac.sparsebundle`, 2 TB, APFS, montada em `/Volumes/TM`. No 27 o `hdiutil create -band-size` não existe mais; usei `diskutil image create blank`.

Mas apareceu o problema: o `df` do `/Volumes/TM` mostra **15 GiB livres**, não 2 TB. O `diskutil` vê 2 TB de container, mas o sparsebundle herda o espaço livre do disco local — o Google Drive File Provider reporta o disco, não a cota de 5 TB. Se o Time Machine usar `df`, o backup inicial de 187 GB não cabe.

Testa assim:
```bash
sudo tmutil setdestination -a /Volumes/TM
sudo tmutil startbackup --block
```
Se der falta de espaço, é exatamente isso. Para usar os 5 TB de verdade, restic/Arq ou gateway SMB resolvem melhor.

Se quiser desmontar: `diskutil image detach /Volumes/TM`.

## 2026-12-11 07:09 — Luiz

*[imagem: /Users/luizinho/Library/Application Support/Spike/Attachments/6E8046FD-C749-41B0-AE3B-4997A4EF3689/Image.png]*

## 2026-12-11 07:09 — Spike

É isso: não é o formato, é o disco hospedeiro. ASIF e UDSB são esparsos — a capacidade é 4 TB, mas o “Disponível” é o espaço real do volume onde o arquivo está. Como os dois estão no Desktop (disco de 228 GB com ~16 GB livres), ambos mostram 16/17 GB.

No Google Drive vai dar o mesmo: o File Provider reporta o disco local, não a cota de 5 TB. Foi o que o `/Volumes/TM` mostrou (15 GiB).

Para o Time Machine enxergar 4 TB, a imagem precisa estar num volume que reporte 4 TB livres: SSD externo de 4 TB, NAS/SMB com 4 TB, ou um mount de nuvem que reporte a cota (rclone). No Drive via File Provider, não.

E pro Drive, UDSB (bundle) é melhor que ASIF (arquivo único): o ASIF teria que subir o arquivo inteiro; o UDSB sobe banda por banda. Se quiser TM nos 5 TB, o gateway SMB é o caminho.

## 2026-12-11 07:10 — Luiz

Cara, ele não lê mais o volume virtual, né? Ele lê o volume físico lá do servidor.

## 2026-12-11 07:10 — Spike

Quase isso. Ele lê o volume virtual montado, mas o “Disponível” desse volume é o espaço livre do **volume físico que guarda o arquivo**. No Google Drive, esse físico é o teu disco local (o cache do File Provider), não o servidor do Google — por isso 15 GB, mesmo com 4,92 TB na nuvem. Num NAS/SMB, aí sim seria o disco do servidor.

A capacidade (4 TB) é só o teto virtual; o disponível é o host. O Time Machine olha o disponível, então acha que o destino tem 15 GB e não aceita um backup de 187 GB. A cota do Google não entra no `df`/`statfs`.

Por isso os ASIF/UDSB no Desktop mostram 16/17 GB: o host é o mesmo disco de 228 GB. Para o TM ver 4/5 TB, o host precisa reportar isso — SSD externo de 4 TB, NAS/SMB, ou um mount de nuvem que reporte a cota (rclone).

## 2026-12-11 07:11 — Luiz

Entendi mais ou menos. É o Google Drive que não deixa, não deixa ter um arquivo, digamos assim, tão gigante, né? Ele tem a limitação lá, né?

## 2026-12-11 07:11 — Spike

Não é o Google. O Drive aceita até **5 TB por arquivo** e **750 GB de upload por dia**. O que te limita é o disco local: o Drive for Desktop é File Provider, então o “disponível” que ele reporta é o do teu SSD (15 GB), não a cota de 5 TB. A imagem esparsa herda esse número.

Se o SSD tivesse 4 TB livres, a imagem mostraria 4 TB e o TM aceitaria. O Google só entraria como limite se você passasse de 5 TB por arquivo ou dos 750 GB/dia.

E o UDSB nem é um arquivo único: são milhares de bandas de 64 MB. O Google armazena numa boa; o problema é o host local.

Fonte: [limites de armazenamento e upload do Google Drive](https://knowledge.workspace.google.com/admin/drive/storage-and-upload-limits-for-google-workspace).

## 2026-12-11 07:12 — Luiz

Claro que o Google não ia deixar fazer uma coisa dessa num armazenamento doméstico, né, cara?

## 2026-12-11 07:12 — Spike

Na real, o Google deixa: 5 TB por arquivo, mesmo no plano doméstico. O 4 TB caberia.

O problema não é a cota nem ser “doméstico”; é o Drive for Desktop ser **sync, não block storage**. Ele não reporta a cota pro macOS, e o cache local vira o limite. Um Workspace com 10 TB teria o mesmo comportamento.

O Drive não foi feito pra ser disco de Time Machine; foi feito pra arquivos. Por isso Arq/restic, que falam direto com a API, funcionam — e a imagem montada não.

## 2026-12-11 07:13 — Luiz

Bom, deixa rolar. Não vamos ficar dar dando soco em ponta de faca.

## 2026-12-11 07:13 — Spike

Beleza. A imagem de 2 TB está montada em `/Volumes/TM`; não mexo mais.

Se quiser testar o TM, falta só `sudo tmutil setdestination -a /Volumes/TM`. Se não, `diskutil image detach /Volumes/TM` e fica tudo como estava. Quando quiser, o caminho estável é restic/Arq ou gateway SMB.

## 2026-12-11 07:14 — Luiz

Aquela tela Gimbal, eu quero chamar de "Desautomação". Tudo ali será manual.

## 2026-12-11 07:15 — Spike

Feito: a tela/aba agora é **Desautomação**.

- Título da aba, header, tag, Shortcuts e descrição do iCloud atualizados.
- Mantive o ID interno `gimbal` pra não quebrar deep links/settings, e o status do hardware continua “Procurando gimbal…/Gimbal não encontrado”.
- Os controles seguem manuais: pad de Pan/Tilt + sensibilidade.

O que ainda é automático: conectar ao abrir e adotar a posição atual (sem mover). Se “tudo manual” incluir isso, eu troco por botão de conectar.

Compilou. A instância aberta (pid 15630) ainda está no build antigo; só muda depois de relançar. Não commitei. Arquivo principal: [GimbalView.swift](/Users/luizinho/Developer/SmartiumTools/SmartiumTools/Gimbal/GimbalView.swift).

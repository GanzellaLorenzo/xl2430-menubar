# xl2430-menubar

Ícone na barra do macOS para trocar o perfil de strobing do **BenQ XL2430**.

Um arquivo Swift, zero dependências, sem polling: o estado do monitor só é lido
quando você abre o menu.

```
🖥 ▾
├─ ✓ Leitura          blur off · brilho 70
├─ Brilho            ▸ 50 / 70 / 100
├─ Entrada           ▸ ✓ HDMI-1 (Mac) / DisplayPort (PC)
├───────────────
├─ blur off · brilho 70
├───────────────
└─ Sair
```

`Leitura` aplica o perfil inteiro (blur off, gamma 3, vibrance 9, brilho 70). O
submenu **Brilho** mexe só no `0x10`, para ajustar na hora sem reaplicar o resto —
útil porque a luz do ambiente muda e o perfil não deveria.

**Só o perfil de leitura.** No Mac o monitor não serve para jogar — os perfis de
strobing ficam no app do Windows. Aqui basta uma coisa: transformar o painel em
algo confortável para texto.

O gamma muda com a entrada: a 110 Hz (DisplayPort) o painel perde gamma e o
valor certo é o preset **5**; a 60 Hz (HDMI) o certo é o **3**. Usar 5 em 60 Hz
esmaga as sombras e é a causa mais comum de "texto ruim" nesse monitor.

Brilho 70 é o padrão porque este painel tem 18 mil horas — o equivalente a 25
num painel novo é escuro demais aqui.

O item marcado é deduzido do estado real (`0x4D` e `0x10`), não de memória do app.

## Instalar

```bash
make            # gera XL2430.app
make run        # abre
make install    # copia para /Applications
```

Não sobe no login. Abra quando for usar:

```bash
open /Applications/XL2430.app
```

Se algum dia quiser que suba sozinho, o LaunchAgent está no repo — mas o padrão é
manual, de propósito: é uma ferramenta de sessão, não um serviço.

```bash
make agent      # opcional: instala + carrega o LaunchAgent
make unagent    # remove
```

## Duas máquinas no mesmo monitor

Brilho e strobe ficam no monitor, não por entrada. Com o PC no DisplayPort e o
Mac no HDMI, os dois apps escrevem os mesmos registradores:

- **Leitura** no Mac → brilho 70 e blur off nas duas máquinas
- **Game** no PC → brilho 100 e blur on nas duas máquinas

Vale o último que rodou, e o monitor mantém isso em qualquer entrada. É o
comportamento esperado — basta aplicar o perfil da máquina onde você está.

---

## Por que DDC/CI na mão

`m1ddc` e `ddcctl` expõem brilho, contraste e entrada — **não VCP arbitrário**.
Sem isso não dá para desligar o Blur Reduction (`0x4D`) nem mexer no Color
Vibrance (`0x89`), que é justamente o que o perfil de leitura precisa.

Em Macs com chip Apple o display é gerenciado pelo coprocessador DCP e o I²C
fica atrás do `IOAVService`, uma SPI do IOKit sem header público. Os símbolos
são declarados com `@_silgen_name`:

```
IOAVServiceCreateWithService(allocator, service) -> IOAVServiceRef
IOAVServiceWriteI2C(service, 0x37, 0x51, buffer, size)
IOAVServiceReadI2C (service, 0x37, 0x51, buffer, size)
```

Pacote DDC/CI (VESA 1.1):

```
set: [0x51][0x84][0x03][VCP][hi][lo][chk]     chk = 0x6E ^ todos anteriores
get: [0x51][0x82][0x01][VCP][chk]
```

O endereço do monitor (`0x6E`) viaja no endereço I²C `0x37`; o offset da chamada
é `0x51`. Uma escrita isolada às vezes é descartada sem erro, por isso o envio é
repetido.

## O que este app nunca faz

**Nunca escreve `0xDC` (picture mode).** Nesse monitor essa escrita trava o
scanout e produz imagem dupla de tela inteira, que só um bounce do dispositivo
de vídeo (ou desligar e ligar o monitor) desfaz.

**Nem `0x4E` (Area).** A transição de Area também travou o scaler sozinha, e por
isso o valor é fixo em 48 — no perfil, `area = 0` significa "não mexe".

Os dois estão no blocklist do `--vcp`, que recusa a escrita com o motivo:

```
$ xl2430-menubar --vcp 0xdc=0
recusado: 0xDC - picture mode: a escrita trava o scaler (imagem dupla)
```

Se você apertar por acidente um dos botões do S-Switch, o monitor vai para
FPS1/FPS2/RTS e volta ao Standard **segurando Return por 8 s** — esse caminho é
interno do firmware e não trava.

## HDMI funciona — mas com outro endereço

No M1 Pro o HDMI não é nativo: o sinal sai em DisplayPort e passa por um bridge
**MegaChips MCDP29xx**. Nesse caminho o DDC/CI tem três particularidades, todas
medidas neste monitor:

| Item | Valor |
|---|---|
| chip address | **`0xB7`** (não `0x37`) |
| offset | **`0x00`** (não `0x51`) |
| ordem dos bytes | `[6..7]` = **máximo**, `[8..9]` = **atual** (invertida) |
| writes | mandar **duas vezes**, 10 ms de intervalo |
| leitura | esperar **50 ms** antes de ler |
| opcode no reply | pode vir **`0x02`** em vez de `0x82` |

Sem isso o conversor responde um frame NULL perfeitamente válido:

```
6E 80 BE      checksum = 0x50 ^ 0x6E ^ 0x80 = 0xBE
```

que parece resposta do monitor e não é. O EDID (`0x50`) lê normalmente nos dois
modos, então o barramento parecer vivo enquanto o DDC nunca chega.

A detecção é pela propriedade `EPICProviderClass` do **nó pai** do
`DCPAVServiceProxy`:

```swift
IORegistryEntryCreateCFProperty(parent, "EPICProviderClass", ...)
  == "AppleDCPMCDP29XX"   →  chip 0xB7, offset 0x00
```

O `ioreg` mostra a cadeia assim:

```
DCPAVServiceProxy  (Location=External)
  └─ dispext0:dcpav-service-epic:0   EPIC = AppleDCPMCDP29XX
```

### Diagnóstico

```bash
/Applications/XL2430.app/Contents/MacOS/xl2430-menubar --probe
/Applications/XL2430.app/Contents/MacOS/xl2430-menubar --vcp 0x87        # le
/Applications/XL2430.app/Contents/MacOS/xl2430-menubar --vcp 0x87=6      # escreve
```

```
chip=0xB7 offset=0x00
0x4D blur       0 (max 1)
0x10 bright     70 (max 100)
0x12 contrast   50 (max 100)
0x72 gamma      120 (max 160)
0x87 sharpness  6 (max 10)
0x89 vibrance   9 (max 20)
0x4E area       48 (max 100)
0x4F intensity  24 (max 25)
0xDC mode       0 (max 23)
0x60 input      17 (max 14)
0xF0 ama        1 (max 2)
```

## Trocar de entrada pelo menu

`Entrada → DisplayPort (PC)` escreve `0x60 = 0x0F`; `HDMI-1 (Mac)` escreve `0x11`.
O check vem do valor lido do monitor.

**Funciona nos dois sentidos**, medido: com o monitor exibindo o DisplayPort, este
Mac ainda alcança o monitor pela HDMI e consegue mandá-lo de volta. O que não é
confiável é a *leitura* durante a troca — o canal DDC fica instável por 1–2 s e
devolve "sem resposta" ou o valor antigo. Por isso a troca é feita com
retentativa e confirmação:

```
$ xl2430-menubar --input dp
input = 15
$ xl2430-menubar --input hdmi
input = 17
```

Cada tentativa reabre o `IOAVService`, porque o serviço criado antes da troca
para de responder. Sem isso o menu mostrava "não confirmou" em uma troca que
tinha dado certo.

Se o monitor estiver com `System → Other Settings → Input Auto Switch` em ON, ele
pode escolher entrada sozinho e desfazer a seleção. Deixe OFF.

---

## VCPs além do básico

Varredura completa feita neste monitor. Todos esses respondem a Get:

| VCP | Nome | Faixa | Valor de fábrica |
|---|---|---|---|
| `0x10` | brilho | 0–100 | 100 |
| `0x12` | contraste | 0–100 | 50 |
| `0x14` | color preset | 1–11 | 11 (user) |
| `0x16` `0x18` `0x1A` | ganho R / G / B | 0–100 | 99 / 100 / 99 |
| `0x60` | entrada | 0x03 DVI · 0x0F DP · 0x11 HDMI-1 · 0x12 HDMI-2 | 17 = HDMI-1 |
| `0x72` | gamma | 80 / 100 / 120 / 140 / 160 | 120 (3) |
| `0x86` | display mode | 2 = Full | 2 |
| `0x87` | **nitidez** | 1–10, **5 é neutro** | 5 |
| `0x89` | vibrance | 0–20 | 10 |
| `0x8A` | saturação | 0–100 | 50 |
| `0xB6` | tecnologia do painel | 3 | 3 |
| `0xD5` | Instant Mode | 0–1 | 1 |
| `0xD6` | power mode | 1 = on | 1 |
| `0xF0` | AMA | 0 off · 1 high · 2 premium | 1 |

`0x87` acima de 5 cria halo de 1 px em texto preto (realce de borda) — parece
mais nítido de longe e embola de perto em corpo pequeno. Abaixo de 5 suaviza.
Como o monitor está em 1080p nativo nessa entrada, **5 é o valor correto**;
mude só se preferir o realce.

---

## Limitações

- HDMI nesse monitor é 60 Hz por hardware. É por isso que o perfil Leitura
  desliga o Blur Reduction: a 60 Hz o strobing vira flicker puro.
- **Faixa RGB e formato de cor do link não são legíveis por software.** O EDID
  deste monitor anuncia YCbCr 4:2:2 e 4:4:4 no bloco CEA, então o macOS *pode*
  escolher 4:2:2 — que borra texto colorido.
  O OSD **não informa** o formato: `System → Information` mostra só Model Name,
  Input, Current Resolution e Optimum Resolution (confirmado no manual, pág. 54).
  Só dá para julgar visualmente, por franja colorida em texto, ou removendo o
  YCbCr do EDID.
  O que dá para garantir por OSD é a faixa: `Display → HDMI RGB PC Range` deve
  estar em **`RGB (0 ~ 255)`** (o outro valor é `RGB (16 ~ 235)`).
- O perfil de cor que o macOS aplica vem do EDID; não há ICC customizado.
  Se quiser neutralizar, `Ajustes → Monitores → Perfil de cor`.

## Relacionado

O lado Windows (app, keeper, EDID, pesquisa completa):
[benq-xl2430-switch-tweaker](https://github.com/GanzellaLorenzo/benq-xl2430-switch-tweaker)

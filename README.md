# xl2430-menubar

Ícone na barra do macOS para trocar o perfil de strobing do **BenQ XL2430**.

Um arquivo Swift, zero dependências, sem polling: o estado do monitor só é lido
quando você abre o menu.

```
🖥 ▾
├─ ✓ Leitura      blur off · brilho 25 · vibrance 9
├───────────────
├─ blur on · brilho 100
├───────────────
└─ Sair
```

**Só o perfil de leitura.** No Mac o monitor não serve para jogar — os perfis de
strobing ficam no app do Windows. Aqui basta uma coisa: transformar o painel em
algo confortável para texto.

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

- **Leitura** no Mac → brilho 25 e blur off nas duas máquinas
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

Se você apertar por acidente um dos botões do S-Switch, o monitor vai para
FPS1/FPS2/RTS e volta ao Standard **segurando Return por 8 s** — esse caminho é
interno do firmware e não trava.

## HDMI não funciona (limitação do Mac, não do app)

No M1 Pro o HDMI não é nativo — o barramento sai do DisplayPort e passa por um
conversor:

```
port-hdmi-1
  └─ dp2hdmi-gpio
```

Esse conversor **não entrega o canal DDC**. Testado com quatro variantes de
pacote (src-first, dst-first, offset 0x00, src 0x50) e dois VCPs diferentes: todas
voltam exatamente o mesmo NAK,

```
6E 80 BE    (0x80 = nenhum byte de dados)
```

com `IOAVServiceWriteI2C` e `IOAVServiceReadI2C` retornando sucesso. Ou seja: o
I²C responde, o monitor é que nunca recebe a pergunta.

**Use USB-C → DisplayPort.** O DP alt mode é direto, sem conversor, e é o caminho
que o `m1ddc` e o BetterDisplay suportam.

---

## Limitações

- HDMI nesse monitor é 60 Hz por hardware. É por isso que o perfil Leitura
  desliga o Blur Reduction: a 60 Hz o strobing vira flicker puro.
- **Compila e roda, mas não foi exercitado com o monitor conectado** durante o
  desenvolvimento. O primeiro teste é abrir o menu e ver se o estado aparece.

## Relacionado

O lado Windows (app, keeper, EDID, pesquisa completa):
[benq-xl2430-switch-tweaker](https://github.com/GanzellaLorenzo/benq-xl2430-switch-tweaker)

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

Para subir sozinho no login:

```bash
make agent      # instala em /Applications e carrega um LaunchAgent
make unagent    # remove
```

O LaunchAgent (`com.ganzella.xl2430.plist`) é mais confiável que Item de Login:
roda como processo interativo e sobrevive a logout/login sem duplicar.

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

## Limitações

- HDMI nesse monitor é 60 Hz por hardware. É por isso que o perfil Leitura
  desliga o Blur Reduction: a 60 Hz o strobing vira flicker puro.
- **Compila e roda, mas não foi exercitado com o monitor conectado** durante o
  desenvolvimento. O primeiro teste é abrir o menu e ver se o estado aparece.

## Relacionado

O lado Windows (app, keeper, EDID, pesquisa completa):
[benq-xl2430-switch-tweaker](https://github.com/GanzellaLorenzo/benq-xl2430-switch-tweaker)

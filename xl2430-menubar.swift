// xl2430-menubar — troca o perfil de strobing do BenQ XL2430 pela barra do macOS.
//
// Um arquivo Swift, zero dependências, sem polling: o estado do monitor só é
// lido quando você abre o menu.
//
// O macOS não expõe DDC/CI em cima do IOFramebuffer nos Macs com chip Apple: o
// display é gerenciado pelo coprocessador DCP e o barramento I2C fica atrás do
// IOAVService, uma SPI do IOKit sem header público. Por isso os símbolos são
// declarados com @_silgen_name.
//
// Pacote DDC/CI (VESA 1.1):
//   set: [0x51][0x84][0x03][VCP][hi][lo][chk]   chk = 0x6E ^ todos os anteriores
//   get: [0x51][0x82][0x01][VCP][chk]
// O endereço do monitor (0x6E) viaja no endereço I2C 0x37; o offset é 0x51.

import Cocoa
import IOKit

typealias IOAVServiceRef = CFTypeRef

@_silgen_name("IOAVServiceCreateWithService")
func IOAVServiceCreateWithService(_ allocator: CFAllocator?, _ service: io_service_t) -> Unmanaged<CFTypeRef>?

@_silgen_name("IOAVServiceReadI2C")
func IOAVServiceReadI2C(_ service: CFTypeRef, _ chipAddress: UInt32, _ offset: UInt32,
                        _ data: UnsafeMutableRawPointer, _ size: UInt32) -> IOReturn

@_silgen_name("IOAVServiceWriteI2C")
func IOAVServiceWriteI2C(_ service: CFTypeRef, _ chipAddress: UInt32, _ offset: UInt32,
                         _ data: UnsafeRawPointer, _ size: UInt32) -> IOReturn

// O HDMI do M1 Pro nao e nativo: o sinal sai em DisplayPort e passa por um
// bridge MegaChips MCDP29xx. Ali o DDC/CI responde em dois enderecos diferentes
// (0xB7) e num offset diferente (0x00). Usar 0x37/0x51 devolve um frame NULL
// (6E 80 BE) que tem checksum valido mas nao carrega dado nenhum.
//
// Detectado pela propriedade EPICProviderClass do no pai do DCPAVServiceProxy.

struct DDCLink {
    let service: IOAVServiceRef
    let chip: UInt32
    let offset: UInt32
}

let CHIP_DEFAULT: UInt32 = 0x37
let CHIP_MCDP29XX: UInt32 = 0xB7
let OFFSET_DEFAULT: UInt32 = 0x51
let OFFSET_MCDP29XX: UInt32 = 0x00
let DEST: UInt8 = 0x6E
let SRC: UInt8 = 0x51

func strProp(_ s: io_service_t, _ key: String) -> String? {
    return IORegistryEntryCreateCFProperty(s, key as CFString, kCFAllocatorDefault, 0)?
        .takeRetainedValue() as? String
}

// Sobe um nivel na cadeia de registro. O EPICProviderClass fica no pai do
// DCPAVServiceProxy, nao nele.
func isMCDP29XX(_ proxy: io_service_t) -> Bool {
    var parent: io_registry_entry_t = 0
    guard IORegistryEntryGetParentEntry(proxy, kIOServicePlane, &parent) == KERN_SUCCESS,
          parent != 0 else { return false }
    defer { IOObjectRelease(parent) }
    return strProp(parent, "EPICProviderClass") == "AppleDCPMCDP29XX"
}

func openDisplay() -> DDCLink? {
    var iter: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault,
                                       IOServiceMatching("DCPAVServiceProxy"),
                                       &iter) == KERN_SUCCESS else { return nil }
    defer { IOObjectRelease(iter) }

    while true {
        let service = IOIteratorNext(iter)
        if service == 0 { break }
        defer { IOObjectRelease(service) }

        guard strProp(service, "Location") == "External",
              let svc = IOAVServiceCreateWithService(kCFAllocatorDefault, service)?.takeRetainedValue()
        else { continue }

        let bridge = isMCDP29XX(service)
        return DDCLink(service: svc,
                       chip: bridge ? CHIP_MCDP29XX : CHIP_DEFAULT,
                       offset: bridge ? OFFSET_MCDP29XX : OFFSET_DEFAULT)
    }
    return nil
}

func checksum(_ bytes: [UInt8]) -> UInt8 {
    var c: UInt8 = DEST
    for b in bytes { c ^= b }
    return c
}

@discardableResult
func ddcWrite(_ link: DDCLink, _ vcp: UInt8, _ value: UInt16) -> Bool {
    var packet: [UInt8] = [SRC, 0x84, 0x03, vcp,
                           UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    packet.append(checksum(packet))

    // O bridge descarta o primeiro pacote: mandar duas vezes, 10 ms apartadas.
    var ok = false
    for _ in 0..<2 {
        let r = packet.withUnsafeBytes {
            IOAVServiceWriteI2C(link.service, link.chip, link.offset, $0.baseAddress!, UInt32(packet.count))
        }
        if r == kIOReturnSuccess { ok = true }
        usleep(10_000)
    }
    return ok
}

func ddcRead(_ link: DDCLink, _ vcp: UInt8) -> (cur: UInt16, max: UInt16)? {
    var packet: [UInt8] = [SRC, 0x82, 0x01, vcp]
    packet.append(checksum(packet))

    for _ in 0..<2 {
        _ = packet.withUnsafeBytes {
            IOAVServiceWriteI2C(link.service, link.chip, link.offset, $0.baseAddress!, UInt32(packet.count))
        }
        usleep(10_000)
    }
    // O bridge precisa de ~50 ms antes de servir a resposta.
    usleep(50_000)

    var reply = [UInt8](repeating: 0, count: 12)
    let r = reply.withUnsafeMutableBytes {
        IOAVServiceReadI2C(link.service, link.chip, link.offset, $0.baseAddress!, 12)
    }
    // O bridge devolve o opcode como 0x02, nao 0x82 como manda a spec VESA.
    // Aceita os dois e valida pelo VCP no byte 4.
    guard r == kIOReturnSuccess,
          reply[0] == DEST,
          reply[2] == 0x82 || reply[2] == 0x02,
          reply[4] == vcp
    else { return nil }

    // Neste bridge os bytes 6-7 sao o MAXIMO e 8-9 o valor atual (a ordem
    // inversa da maioria das implementacoes). Confirmado comparando com os
    // valores que o OSD mostra: area 48/100, intensity 24/25, vibrance 10/20.
    let maxValue = (UInt16(reply[6]) << 8) | UInt16(reply[7])
    let current  = (UInt16(reply[8]) << 8) | UInt16(reply[9])
    return (current, maxValue)
}

// MARK: - Perfis

struct Profile {
    let name: String
    let blur: UInt16
    let brightness: UInt16
    let vibrance: UInt16
    let area: UInt16
    let intensity: UInt16
    let gamma: UInt16
}

// No Mac o monitor so serve para leitura: nao faz sentido oferecer os perfis
// de jogo aqui. O lado Windows (XL2430.exe) e que cuida dos perfis de strobing.
let profiles: [Profile] = [
    Profile(name: "Leitura", blur: 0, brightness: 70, vibrance: 9, area: 0, intensity: 0, gamma: 120),
]

// MARK: - Aplicar

func apply(_ p: Profile, to link: DDCLink) {
    // Nunca escreve 0xDC: mudar o picture mode por DDC trava o scanout desse
    // monitor e deixa a imagem dupla.
    ddcWrite(link, 0x4D, p.blur)
    usleep(150_000)
    ddcWrite(link, 0x10, p.brightness)
    usleep(150_000)
    ddcWrite(link, 0x89, p.vibrance)
    usleep(150_000)

    // Gamma 5 (160) e o valor certo a 110 Hz, onde o painel perde gamma. A 60 Hz
    // (HDMI) o valor correto e o 3 (120) - o 5 esmaga as sombras.
    ddcWrite(link, 0x72, p.gamma)
    usleep(150_000)

    if p.area != 0 {
        ddcWrite(link, 0x4E, p.area)
        usleep(150_000)
        ddcWrite(link, 0x4F, p.intensity)
        usleep(150_000)
    }
}

// Troca de entrada com retentativa. Neste monitor a escrita em 0x60 chega
// mesmo quando ele esta exibindo a outra entrada, mas a leitura fica instavel
// durante a troca - entao confirmar exige varias tentativas, reabrindo o
// servico a cada uma.
func switchInput(to value: UInt16) -> Bool {
    for _ in 0..<3 {
        guard let link = openDisplay() else { continue }
        ddcWrite(link, 0x60, value)
        for _ in 0..<4 {
            usleep(350_000)
            if let v = ddcRead(link, 0x60), v.cur == value { return true }
        }
    }
    return false
}

// MARK: - App

class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var item: NSStatusItem!
    var menu: NSMenu!
    var link: DDCLink?
    var statusLine: NSMenuItem!
    var profileItems: [NSMenuItem] = []
    var brightnessItems: [NSMenuItem] = []
    let brightnessValues: [UInt16] = [50, 70, 100]
    var inputItems: [NSMenuItem] = []
    let inputValues: [(String, UInt16)] = [("HDMI-1 (Mac)", 0x11), ("DisplayPort (PC)", 0x0F)]

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            if let img = NSImage(systemSymbolName: "display", accessibilityDescription: "XL2430") {
                img.isTemplate = true
                button.image = img
            } else {
                button.title = "XL"
            }
            button.toolTip = "XL2430"
        }

        menu = NSMenu()
        menu.delegate = self

        for p in profiles {
            let mi = NSMenuItem(title: p.name, action: #selector(applyProfile(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = p.name
            menu.addItem(mi)
            profileItems.append(mi)
        }

        let brightnessMenu = NSMenu()
        for v in brightnessValues {
            let mi = NSMenuItem(title: String(v), action: #selector(applyBrightness(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = v
            brightnessMenu.addItem(mi)
            brightnessItems.append(mi)
        }
        let brightnessRoot = NSMenuItem(title: "Brilho", action: nil, keyEquivalent: "")
        brightnessRoot.submenu = brightnessMenu
        menu.addItem(brightnessRoot)

        let inputMenu = NSMenu()
        for (label, value) in inputValues {
            let mi = NSMenuItem(title: label, action: #selector(selectInput(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = value
            inputMenu.addItem(mi)
            inputItems.append(mi)
        }
        let inputRoot = NSMenuItem(title: "Entrada", action: nil, keyEquivalent: "")
        inputRoot.submenu = inputMenu
        menu.addItem(inputRoot)

        menu.addItem(.separator())

        statusLine = NSMenuItem(title: "lendo...", action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Sair", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)

        item.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        refresh()
    }

    func refresh() {
        guard let link = openDisplay() else {
            statusLine.title = "monitor não encontrado"
            profileItems.forEach { $0.state = .off }
            return
        }

        // Se o monitor nao responde (outra entrada ativa, cabo fora), nao invente
        // valores: diga que nao respondeu.
        guard let blurV = ddcRead(link, 0x4D), let brightV = ddcRead(link, 0x10) else {
            statusLine.title = "monitor não responde"
            profileItems.forEach { $0.state = .off }
            return
        }

        let blur = blurV.cur
        let bright = brightV.cur
        if let inputV = ddcRead(link, 0x60) {
            for mi in inputItems {
                mi.state = ((mi.representedObject as? UInt16) == inputV.cur) ? .on : .off
            }
        }
        for mi in profileItems { mi.state = (blur == 0) ? .on : .off }
        for mi in brightnessItems {
            mi.state = ((mi.representedObject as? UInt16) == bright) ? .on : .off
        }

        statusLine.title = String(format: "blur %@ · brilho %d", blur == 1 ? "on" : "off", bright)
    }

    @objc func selectInput(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? UInt16 else { return }
        statusLine.title = "trocando entrada..."
        DispatchQueue.global().async {
            let ok = switchInput(to: value)
            DispatchQueue.main.async {
                if ok {
                    self.refresh()
                } else {
                    // A troca pode ter acontecido mesmo sem confirmacao: o canal
                    // DDC fica instavel enquanto o monitor muda de fonte.
                    self.statusLine.title = "entrada sem retorno"
                    self.inputItems.forEach { $0.state = .off }
                }
            }
        }
    }

    @objc func applyBrightness(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? UInt16,
              let link = openDisplay() else { return }
        ddcWrite(link, 0x10, value)
        usleep(250_000)
        refresh()
    }

    @objc func applyProfile(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String,
              let p = profiles.first(where: { $0.name == name }) else { return }
        guard let link = openDisplay() else {
            statusLine.title = "monitor não encontrado"
            return
        }
        apply(p, to: link)
        refresh()
    }
}

// Uso pela linha de comando:
//   xl2430-menubar --probe            le o estado e sai
//   xl2430-menubar --apply leitura    aplica um perfil e sai
//   xl2430-menubar --vcp 0x87         le um VCP
//   xl2430-menubar --vcp 0x87=6       escreve e le de volta
let cliArgs = CommandLine.arguments

// Registradores que nao devem ser escritos por este app, com o motivo:
//   0xDC  picture mode - a escrita trava o scaler e deixa a imagem dupla
//   0x4E  Area          - a transicao tambem travou o scaler (por isso e fixa em 48)
let writeBlocklist: [UInt8: String] = [
    0xDC: "picture mode: a escrita trava o scaler (imagem dupla)",
    0x4E: "area de strobing: a transicao ja travou o scaler neste monitor",
]

func parseVCP(_ text: String) -> UInt8? {
    let clean = text.lowercased().replacingOccurrences(of: "0x", with: "")
    return UInt8(clean, radix: 16)
}

if let i = cliArgs.firstIndex(of: "--input"), i + 1 < cliArgs.count {
    let wanted = cliArgs[i + 1].lowercased()
    let value: UInt16
    switch wanted {
    case "dp", "displayport": value = 0x0F
    case "hdmi", "hdmi-1":    value = 0x11
    default: print("uso: --input hdmi|dp"); exit(1)
    }
    if switchInput(to: value) {
        print("input = " + String(value))
    } else {
        print("input sem retorno (a troca pode ter acontecido)")
        exit(4)
    }
    exit(0)
}

if let i = cliArgs.firstIndex(of: "--vcp"), i + 1 < cliArgs.count {
    let arg = cliArgs[i + 1]
    let parts = arg.split(separator: "=", maxSplits: 1).map(String.init)
    guard let code = parseVCP(parts[0]) else {
        print("uso: --vcp 0x87   ou   --vcp 0x87=6"); exit(1)
    }
    guard let link = openDisplay() else { print("sem display externo"); exit(2) }

    if parts.count == 2 {
        guard let value = UInt16(parts[1]) else {
            print("valor invalido: " + parts[1]); exit(1)
        }
        if let reason = writeBlocklist[code] {
            print("recusado: 0x" + String(format: "%02X", code) + " - " + reason)
            exit(3)
        }
        ddcWrite(link, code, value)
        usleep(400_000)
    }

    if let v = ddcRead(link, code) {
        print("0x" + String(format: "%02X", code)
              + String(format: " = %d (max %d)", v.cur, v.max))
    } else {
        print("0x" + String(format: "%02X", code) + " = sem resposta")
    }
    exit(0)
}

if let i = cliArgs.firstIndex(of: "--brightness"), i + 1 < cliArgs.count {
    guard let value = UInt16(cliArgs[i + 1]), value <= 100 else {
        print("uso: --brightness 0-100"); exit(1)
    }
    guard let link = openDisplay() else { print("sem display externo"); exit(2) }
    ddcWrite(link, 0x10, value)
    usleep(400_000)
    if let v = ddcRead(link, 0x10) {
        print("bright = " + String(v.cur) + " (max " + String(v.max) + ")")
    } else {
        print("bright = sem resposta")
    }
    exit(0)
}

if let i = cliArgs.firstIndex(of: "--apply"), i + 1 < cliArgs.count {
    let wanted = cliArgs[i + 1].lowercased()
    guard let link = openDisplay() else { print("sem display externo"); exit(2) }
    guard let p = profiles.first(where: { $0.name.lowercased() == wanted }) else {
        print("perfil desconhecido: " + wanted + " (use leitura)")
        exit(1)
    }
    apply(p, to: link)
    usleep(400_000)
    for (name, code) in [("blur", UInt8(0x4D)), ("bright", UInt8(0x10)), ("vibrance", UInt8(0x89)), ("gamma", UInt8(0x72))] {
        if let v = ddcRead(link, code) {
            print(name + " = " + String(v.cur))
        } else {
            print(name + " = sem resposta")
        }
    }
    exit(0)
}

// Modo de diagnostico: `XL2430.app/Contents/MacOS/xl2430-menubar --probe`
// imprime o estado e sai. Nao abre a barra.
if CommandLine.arguments.contains("--probe") {
    guard let link = openDisplay() else {
        print("sem display externo")
        exit(2)
    }
    print(String(format: "chip=0x%02X offset=0x%02X", link.chip, link.offset))
    let known: [(String, UInt8)] = [
        ("blur", 0x4D), ("bright", 0x10), ("contrast", 0x12),
        ("gamma", 0x72), ("sharpness", 0x87), ("vibrance", 0x89),
        ("area", 0x4E), ("intensity", 0x4F), ("mode", 0xDC),
        ("input", 0x60), ("ama", 0xF0),
    ]
    for (name, code) in known {
        let label = name.padding(toLength: 10, withPad: " ", startingAt: 0)
        if let v = ddcRead(link, code) {
            print("0x" + String(format: "%02X", code) + " " + label
                  + String(format: " %d (max %d)", v.cur, v.max))
        } else {
            print("0x" + String(format: "%02X", code) + " " + label + " sem resposta")
        }
        usleep(60_000)
    }
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()

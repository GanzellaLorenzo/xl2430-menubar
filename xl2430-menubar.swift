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

let CHIP: UInt32 = 0x37
let OFFSET: UInt32 = 0x51
let DEST: UInt8 = 0x6E
let SRC: UInt8 = 0x51

// MARK: - DDC

func findExternalDisplay() -> IOAVServiceRef? {
    var iter: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault,
                                       IOServiceMatching("DCPAVServiceProxy"),
                                       &iter) == KERN_SUCCESS else { return nil }
    defer { IOObjectRelease(iter) }

    while true {
        let service = IOIteratorNext(iter)
        if service == 0 { break }
        defer { IOObjectRelease(service) }

        let loc = IORegistryEntryCreateCFProperty(service, "Location" as CFString,
                                                  kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String

        if loc == "External",
           let svc = IOAVServiceCreateWithService(kCFAllocatorDefault, service)?.takeRetainedValue() {
            return svc
        }
    }
    return nil
}

func checksum(_ bytes: [UInt8]) -> UInt8 {
    var c: UInt8 = DEST
    for b in bytes { c ^= b }
    return c
}

@discardableResult
func ddcWrite(_ svc: IOAVServiceRef, _ vcp: UInt8, _ value: UInt16) -> Bool {
    var packet: [UInt8] = [SRC, 0x84, 0x03, vcp,
                           UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    packet.append(checksum(packet))

    // Uma escrita isolada às vezes é descartada sem erro: manda duas vezes.
    var ok = false
    for _ in 0..<2 {
        let r = packet.withUnsafeBytes {
            IOAVServiceWriteI2C(svc, CHIP, OFFSET, $0.baseAddress!, UInt32(packet.count))
        }
        if r == kIOReturnSuccess { ok = true }
        usleep(60_000)
    }
    return ok
}

func ddcRead(_ svc: IOAVServiceRef, _ vcp: UInt8) -> (cur: UInt16, max: UInt16)? {
    var packet: [UInt8] = [SRC, 0x82, 0x01, vcp]
    packet.append(checksum(packet))

    let w = packet.withUnsafeBytes {
        IOAVServiceWriteI2C(svc, CHIP, OFFSET, $0.baseAddress!, UInt32(packet.count))
    }
    guard w == kIOReturnSuccess else { return nil }
    usleep(80_000)

    var reply = [UInt8](repeating: 0, count: 12)
    let r = reply.withUnsafeMutableBytes {
        IOAVServiceReadI2C(svc, CHIP, OFFSET, $0.baseAddress!, 12)
    }
    guard r == kIOReturnSuccess, reply[0] == DEST, reply[2] == 0x82, reply[3] >= 0x02 else {
        return nil
    }
    return ((UInt16(reply[6]) << 8) | UInt16(reply[7]),
            (UInt16(reply[8]) << 8) | UInt16(reply[9]))
}

// MARK: - Perfis

struct Profile {
    let name: String
    let blur: UInt16
    let brightness: UInt16
    let vibrance: UInt16
    let area: UInt16
    let intensity: UInt16
}

// No Mac o monitor so serve para leitura: nao faz sentido oferecer os perfis
// de jogo aqui. O lado Windows (XL2430.exe) e que cuida dos perfis de strobing.
let profiles: [Profile] = [
    Profile(name: "Leitura", blur: 0, brightness: 25, vibrance: 9, area: 0, intensity: 0),
]

// MARK: - App

class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var item: NSStatusItem!
    var menu: NSMenu!
    var service: IOAVServiceRef?
    var statusLine: NSMenuItem!
    var profileItems: [NSMenuItem] = []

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
        service = findExternalDisplay()
        guard let svc = service else {
            statusLine.title = "monitor não encontrado"
            profileItems.forEach { $0.state = .off }
            return
        }

        // Se o monitor nao responde (outra entrada ativa, cabo fora), nao invente
        // valores: diga que nao respondeu.
        guard let blurV = ddcRead(svc, 0x4D), let brightV = ddcRead(svc, 0x10) else {
            statusLine.title = "monitor não responde"
            profileItems.forEach { $0.state = .off }
            return
        }

        let blur = blurV.cur
        let bright = brightV.cur
        let leitura = (blur == 0 && bright <= 40)
        for mi in profileItems { mi.state = leitura ? .on : .off }

        statusLine.title = String(format: "blur %@ · brilho %d", blur == 1 ? "on" : "off", bright)
    }

    @objc func applyProfile(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String,
              let p = profiles.first(where: { $0.name == name }) else { return }
        guard let svc = findExternalDisplay() else {
            statusLine.title = "monitor não encontrado"
            return
        }

        // Nunca escreve 0xDC: mudar o picture mode por DDC trava o scanout
        // desse monitor e deixa a imagem dupla.
        ddcWrite(svc, 0x4D, p.blur)
        usleep(150_000)
        ddcWrite(svc, 0x10, p.brightness)
        usleep(150_000)
        ddcWrite(svc, 0x89, p.vibrance)
        usleep(150_000)

        if p.area != 0 {
            ddcWrite(svc, 0x4E, p.area)
            usleep(150_000)
            ddcWrite(svc, 0x4F, p.intensity)
            usleep(150_000)
        }

        refresh()
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()

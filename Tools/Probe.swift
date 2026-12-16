import AppKit

@main
struct Probe {
    static func main() throws {
        _ = NSApplication.shared
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let image = try ImageEngine.baseImage(url, maxDimension: 2400)
        print("DECODE \(url.pathExtension.uppercased()) \(image.width) × \(image.height)")
        if CommandLine.arguments.contains("--subject") {
            let subject = try ImageEngine.extractSubject(image)
            let output = URL(fileURLWithPath: "/private/tmp/yinglan-subject-" + UUID().uuidString + ".png")
            try ImageEngine.export(subject, to: output, kind: .png)
            print("SUBJECT \(subject.width) × \(subject.height) alpha=\(subject.alphaInfo.rawValue) OUTPUT \(output.path)")
        }
    }
}

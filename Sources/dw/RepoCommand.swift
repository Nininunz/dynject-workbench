import DynjectCore
import Foundation

func repoCommand(_ args: [String]) {
    guard args.count == 2, args[0] == "inspect" else {
        print("usage: dw repo inspect <https-index-url | local-json-file>  (read-only)")
        exit(2)
    }
    let source = args[1]
    do {
        let index: TweakRepository.Index
        if source.hasPrefix("https://") {
            guard let url = URL(string: source) else { fail("invalid repository URL", 2) }
            index = try TweakRepository.inspect(url)
        } else {
            guard !source.contains("://"),
                  let attributes = try? FileManager.default.attributesOfItem(atPath: source),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? NSNumber,
                  size.intValue <= TweakRepository.maxIndexBytes else {
                fail("expected a regular local JSON file of at most 1 MiB", 2)
            }
            index = try TweakRepository.parse(Data(contentsOf: URL(fileURLWithPath: source)))
        }
        print("repository (unverified): \(index.name)")
        print("source: \(source)")
        print("packages: \(index.packages.count)")
        for entry in index.packages.sorted(by: {
            $0.identifier == $1.identifier ? $0.version > $1.version : $0.identifier < $1.identifier
        }) {
            print("\(entry.identifier) \(entry.version): \(entry.name) — \(entry.summary)")
            print("  \(entry.size) bytes; sha256 \(entry.sha256)")
            print("  \(entry.url.absoluteString)")
        }
        print("read-only preview; catalog claims are unverified and no package was downloaded")
    } catch {
        fail(error.localizedDescription)
    }
}

import Foundation

/// Dispatches each source file in an asset to the matching source-format
/// handler (`PNGSource`, `SVGSource`, `JPEGSource`). Owns filesystem I/O,
/// missing-file detection, and the imageset / appiconset iteration; the
/// handlers own per-format rendition construction.
enum ImageRenderer {
    static func renditions(
        for set: LoadedImageSet,
        svgRasterizer: any SVGRasterizer
    ) throws -> [Rendition] {
        var out: [Rendition] = []
        for image in set.contents.images {
            guard let filename = image.filename, !filename.isEmpty else { continue }
            let src = set.directory.appendingPathComponent(filename)
            guard FileManager.default.fileExists(atPath: src.path) else {
                throw XCAssetCompilerError.missingReferencedFile(asset: set.name, filename: filename)
            }
            guard let format = SourceFormat.detect(filename: filename) else {
                throw XCAssetCompilerError.unsupportedAssetType(filename)
            }
            let bytes = try Data(contentsOf: src)
            let appearance = image.appearances?.first { $0.darkLuminosity }
            switch format {
            case .png:
                let ctx = PNGSource.Context(
                    assetName: set.name,
                    idiom: image.idiom,
                    scale: image.scale,
                    appearance: appearance,
                    gamut: image.displayGamut ?? .sRGB,
                    filename: filename,
                    kind: .image
                )
                out.append(contentsOf: try PNGSource.renditions(bytes: bytes, context: ctx))
            case .svg:
                let ctx = SVGSource.Context(
                    assetName: set.name,
                    idiom: image.idiom,
                    appearance: appearance,
                    filename: filename
                )
                out.append(contentsOf: try SVGSource.renditions(
                    bytes: bytes,
                    context: ctx,
                    rasteriser: svgRasterizer
                ))
            case .jpeg:
                let ctx = JPEGSource.Context(
                    assetName: set.name,
                    idiom: image.idiom,
                    scale: image.scale,
                    appearance: appearance,
                    filename: filename
                )
                out.append(contentsOf: try JPEGSource.renditions(bytes: bytes, context: ctx))
            }
        }
        return out
    }

    static func appIconRenditions(for appIcon: LoadedAppIcon, files: [IconFile]) throws -> [Rendition] {
        var out: [Rendition] = []
        for file in files {
            let filename = file.sourceURL.lastPathComponent
            guard SourceFormat.detect(filename: filename) == .png else {
                throw XCAssetCompilerError.unsupportedAppIconSource(asset: appIcon.name, filename: filename)
            }
            let bytes = try Data(contentsOf: file.sourceURL)
            let scale: Scale = {
                switch file.scale {
                case 1: return .x1
                case 2: return .x2
                case 3: return .x3
                default: return .x1
                }
            }()
            // The appiconset's basename ("AppIcon") is the rendition name in
            // the CSI header for the reference; the per-file outputName
            // ("AppIcon60x60") is only used for CFBundleIconFiles in
            // Info.plist. We pass the source filename through as renditionName
            // because actool uses the filename (not the asset name) here.
            let ctx = PNGSource.Context(
                assetName: appIcon.name,
                idiom: file.idiom,
                scale: scale,
                appearance: nil,
                gamut: .sRGB,
                filename: filename,
                kind: .appIcon
            )
            out.append(contentsOf: try PNGSource.renditions(bytes: bytes, context: ctx))
        }
        return out
    }

    /// The size lists ("MultiSized Image") of an app icon: one per idiom, as actool writes them next to the icon's
    /// bitmaps. Written only when every icon of the set is for an iPhone or an iPad and has the same size in points:
    /// `RenditionKey` files every icon under Icon Index 1, which is actool's index for an icon set of one size only
    /// (a single-size 1024 set, or one size at several scales), and those are the idioms it was measured for. Any
    /// other set gets none, as before: actool numbers the sizes of a set 1, 2, 3... in increasing order, an index
    /// the icons here do not carry. Icons are square, so the width stands for the height.
    static func appIconSizeLists(for appIcon: LoadedAppIcon, files: [IconFile]) -> [Rendition] {
        guard let points = files.first?.pointSize,
              files.allSatisfy({ $0.pointSize == points && ($0.idiom == .iphone || $0.idiom == .ipad) }) else { return [] }
        let side = UInt32(points)
        var idioms: [Idiom] = []
        for file in files where !idioms.contains(file.idiom) { idioms.append(file.idiom) }
        return idioms.map { idiom in
            Rendition(name: appIcon.name, idiom: idiom, scale: .x1, appearance: nil, gamut: nil,
                      body: .multiSized(MultiSizedBody(sizes: [.init(width: side, height: side, index: 1)])))
        }
    }
}

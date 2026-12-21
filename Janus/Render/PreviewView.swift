import JanusKit
import QuartzCore
import UIKit

final class PreviewView: UIView {
    override class var layerClass: AnyClass {
        CAMetalLayer.self
    }

    var metalLayer: CAMetalLayer {
        guard let layer = layer as? CAMetalLayer else { fatalError("PreviewView needs a CAMetalLayer") }
        return layer
    }

    private var range: DynamicRange?
    /// Asked for on each read, for UI tests: a picture that follows a face moves without anything else changing.
    var valueProvider: (() -> String)?

    override var accessibilityValue: String? {
        get { valueProvider?() ?? super.accessibilityValue }
        set { super.accessibilityValue = newValue }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        metalLayer.device = MTLCreateSystemDefaultDevice()
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        backgroundColor = .black
        configure(range: .sdr)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func configure(range: DynamicRange) {
        guard range != self.range else { return }
        self.range = range
        metalLayer.pixelFormat = Compositor.drawableFormat(for: range)
        switch range {
        case .sdr:
            metalLayer.wantsExtendedDynamicRangeContent = false
            metalLayer.edrMetadata = nil
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.itur_709)
        case .hlg:
            metalLayer.wantsExtendedDynamicRangeContent = true
            metalLayer.edrMetadata = CAEDRMetadata.hlg
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.itur_2100_HLG)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.screen.nativeScale ?? traitCollection.displayScale
        metalLayer.contentsScale = scale
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        if metalLayer.drawableSize != size {
            metalLayer.drawableSize = size
        }
    }
}

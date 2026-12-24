import UIKit

extension UIButton.Configuration {
    /// Draws image and texts in `color`, or white without one. A glass button leaves out `baseForegroundColor` and
    /// stays white, so the color goes into the image and the texts themselves: set those first.
    mutating func colorGlass(_ color: UIColor?) {
        baseForegroundColor = color ?? .white
        if let color {
            image = image?.withTintColor(color, renderingMode: .alwaysOriginal)
        } else {
            image = image?.withRenderingMode(.alwaysTemplate)
        }
        attributedTitle?.uiKit.foregroundColor = color
        attributedSubtitle?.uiKit.foregroundColor = color
    }
}

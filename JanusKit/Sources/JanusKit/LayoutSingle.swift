public extension LayoutState {
    static func single(_ camera: CameraPosition) -> LayoutState {
        LayoutState(preset: .pip, primary: camera, panes: [Pane(camera: camera, frame: .full)])
    }

    var isSingle: Bool {
        panes.count == 1
    }
}

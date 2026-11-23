import AppKit
import ArborCore
import SwiftUI

struct ContentView: View {
    @StateObject private var holder = ModelHolder()
    @ViewState private var canvasSize: CGSize = .zero

    private var model: CanvasModel { holder.model }

    var body: some View {
        NavigationSplitView {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
        } detail: {
            VStack(spacing: 0) {
                CanvasView(model: model, viewSize: $canvasSize)
                    .overlay(alignment: .bottom) {
                        if StatusBar.floats { StatusBar(model: model).padding(.horizontal, 12).padding(.bottom, 10) }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        TransfersOverlay().padding(12).padding(.bottom, StatusBar.floats ? 40 : 0)
                    }
                    .overlay(alignment: .top) {
                        if !model.searchText.isEmpty {
                            SearchResultsView(model: model).padding(.top, 12)
                        } else {
                            FullDiskAccessBanner().padding(.top, 12).padding(.horizontal, 16)
                        }
                    }
                if !StatusBar.floats {
                    Divider()
                    StatusBar(model: model)
                }
            }
            .navigationTitle(model.activeTitle)
            .toolbar { toolbar }
            .searchable(text: Bindable(model).searchText, placement: .toolbar, prompt: "Search")
        }
        .background(WindowReader(holder: holder))
        .sheet(isPresented: Binding(get: { AccessGate.shared.needsDecision }, set: { _ in })) {
            AccessWelcomeSheet()
        }
        .focusedSceneValue(\.canvasModel, model)
        .focusedSceneValue(\.canvasSize, canvasSize)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.fitToWindow(canvasSize) } label: {
                Label("Fit to Window", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .help("Fit all panes into the window")

            Button { withAnimation(.smooth) { model.arrangeAutomatically(in: canvasSize) } } label: {
                Label("Arrange Automatically", systemImage: "rectangle.3.group")
            }
            .disabled(!model.isManuallyArranged)
            .help("Put panes you moved back into the automatic layout (⌥⌘L)")

            ViewModeToolbarControls()

            ControlGroup {
                Button { model.zoomOut() } label: { Label("Zoom Out", systemImage: "minus") }
                Button { model.resetZoom() } label: {
                    Text("\(Int((model.zoom * 100).rounded())) %").monospacedDigit().frame(minWidth: 44)
                }
                .help("Actual size")
                Button { model.zoomIn() } label: { Label("Zoom In", systemImage: "plus") }
            }

            Toggle(isOn: Bindable(model).showHidden) {
                Label("Show Hidden Files", systemImage: model.showHidden ? "eye" : "eye.slash")
            }
            .help("Show hidden files")

            Button { addRoot() } label: { Label("Add Root", systemImage: "plus.rectangle.on.rectangle") }
                .help("Add a folder as another root of the graph")
        }
    }

    private func addRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { model.openRoot(url, replacing: false) }
    }
}

// MARK: Focused values so menu commands can reach the window's model

struct CanvasModelKey: FocusedValueKey { typealias Value = CanvasModel }
struct CanvasSizeKey: FocusedValueKey { typealias Value = CGSize }

extension FocusedValues {
    var canvasModel: CanvasModel? {
        get { self[CanvasModelKey.self] }
        set { self[CanvasModelKey.self] = newValue }
    }
    var canvasSize: CGSize? {
        get { self[CanvasSizeKey.self] }
        set { self[CanvasSizeKey.self] = newValue }
    }
}

/// List/Icons switch and, in icon mode, the icon size slider. Applies to every pane.
private struct ViewModeToolbarControls: View {
    @Bindable var prefs = ViewPrefs.shared

    var body: some View {
        if prefs.viewMode == .icons {
            HStack(spacing: 4) {
                Button { prefs.stepThumbnailSize(by: -1) } label: { Image(systemName: "photo").font(.system(size: 9)) }
                    .buttonStyle(.plain)
                    .help("Smaller icons")
                Slider(value: $prefs.thumbnailSize, in: IconGrid.thumbnailRange)
                    .controlSize(.small)
                    .frame(width: 90)
                    .help("Icon size")
                Button { prefs.stepThumbnailSize(by: 1) } label: { Image(systemName: "photo").font(.system(size: 13)) }
                    .buttonStyle(.plain)
                    .help("Larger icons")
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
        }
        Picker("View", selection: $prefs.viewMode) {
            Label("List", systemImage: "list.bullet").tag(PaneViewMode.list)
            Label("Icons", systemImage: "square.grid.2x2").tag(PaneViewMode.icons)
        }
        .pickerStyle(.segmented)
        .help("Show every pane as a list or as icons (⌘1, ⌘2)")
    }
}

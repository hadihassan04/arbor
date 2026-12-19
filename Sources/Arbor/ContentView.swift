import AppKit
import ArborCore
import SwiftUI

struct ContentView: View {
    @StateObject private var holder = ModelHolder()
    @ViewState private var canvasSize: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var model: CanvasModel { holder.model }

    var body: some View {
        NavigationSplitView {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
        } detail: {
            VStack(spacing: 0) {
                CanvasView(model: model, viewSize: $canvasSize)
                    .overlay(alignment: .bottom) {
                        TrailUndoPill()
                            .padding(.bottom, 16)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        VStack(alignment: .trailing, spacing: 8) {
                            TransfersOverlay()
                            TrailStackView()
                        }
                        .padding(12)
                    }
                    .overlay(alignment: .top) {
                        ZStack(alignment: .top) {
                            if !model.searchText.isEmpty {
                                SearchResultsView(model: model)
                                    .padding(.top, 12)
                                    .transition(topOverlayTransition)
                            } else {
                                FullDiskAccessBanner()
                                    .padding(.top, 12)
                                    .padding(.horizontal, 16)
                                    .transition(topOverlayTransition)
                            }
                        }
                        .animation(
                            ArborMotion.resolve(ArborMotion.surface, reduceMotion: reduceMotion),
                            value: model.searchText.isEmpty
                        )
                    }
                Divider()
                    .opacity(holder.chrome.isFullScreen ? 0.3 : 0.6)
                StatusBar(model: model)
            }
            .navigationTitle(model.activeTitle)
            .toolbar { toolbar }
            .arborSeamlessToolbar()
            .searchable(text: Bindable(model).searchText, placement: .toolbar, prompt: "Search")
            .background { ArborWindowGround().ignoresSafeArea() }
        }
        .arborSeamlessToolbar()
        .environment(holder.chrome)
        .background(WindowReader(holder: holder))
        .sheet(isPresented: Binding(get: { AccessGate.shared.needsDecision }, set: { _ in })) {
            AccessWelcomeSheet()
        }
        .focusedSceneValue(\.canvasModel, model)
        .focusedSceneValue(\.canvasSize, canvasSize)
    }

    private var topOverlayTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .scale(scale: 0.97, anchor: .top)
                .combined(with: .opacity)
                .combined(with: .offset(y: -6)),
            removal: .opacity.combined(with: .offset(y: -4))
        )
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                withAnimation(ArborMotion.resolve(ArborMotion.camera, reduceMotion: reduceMotion, allowFade: false)) {
                    model.fitToWindow(canvasSize)
                }
            } label: {
                Label("Fit to Window", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .help("Fit all panes into the window")

            Button {
                withAnimation(ArborMotion.resolve(ArborMotion.camera, reduceMotion: reduceMotion, allowFade: false)) {
                    model.arrangeAutomatically(in: canvasSize)
                }
            } label: {
                Label("Arrange Automatically", systemImage: "rectangle.3.group")
            }
            .disabled(!model.isManuallyArranged)
            .help("Put panes you moved back into the automatic layout (⌥⌘L)")

            ViewModeToolbarControls()

            ControlGroup {
                Button {
                    withAnimation(ArborMotion.resolve(ArborMotion.camera, reduceMotion: reduceMotion, allowFade: false)) {
                        model.zoomOut()
                    }
                } label: { Label("Zoom Out", systemImage: "minus") }
                Button {
                    withAnimation(ArborMotion.resolve(ArborMotion.camera, reduceMotion: reduceMotion, allowFade: false)) {
                        model.resetZoom()
                    }
                } label: { ZoomLabel(model: model) }
                .help("Actual size")
                Button {
                    withAnimation(ArborMotion.resolve(ArborMotion.camera, reduceMotion: reduceMotion, allowFade: false)) {
                        model.zoomIn()
                    }
                } label: { Label("Zoom In", systemImage: "plus") }
            }

            Toggle(isOn: Bindable(model).showHidden) {
                Label("Show Hidden Files", systemImage: model.showHidden ? "eye" : "eye.slash")
                    .contentTransition(.symbolEffect(.replace))
            }
            .help("Show hidden files")
        }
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

/// The zoom percentage. Its own view so that zooming re-renders this label only, not the
/// whole window (split view, toolbar, sidebar) on every zoom step.
private struct ZoomLabel: View {
    let model: CanvasModel
    var body: some View {
        let pct = Int((model.zoom * 100).rounded())
        Text("\(pct) %")
            .monospacedDigit()
            .contentTransition(.numericText(value: Double(pct)))
            .animation(ArborMotion.micro, value: pct)
            .frame(minWidth: 44)
    }
}

/// List/Icons switch and, in icon mode, the icon size slider. Applies to every pane.
private struct ViewModeToolbarControls: View {
    @Bindable var prefs = ViewPrefs.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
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
                .transition(
                    reduceMotion
                        ? .opacity
                        : .opacity.combined(with: .scale(scale: 0.94, anchor: .trailing))
                )
            }
            Picker("View", selection: $prefs.viewMode) {
                Label("List", systemImage: "list.bullet").tag(PaneViewMode.list)
                Label("Icons", systemImage: "square.grid.2x2").tag(PaneViewMode.icons)
            }
            .pickerStyle(.segmented)
            .help("Show every pane as a list or as icons (⌘1, ⌘2)")
        }
        .animation(ArborMotion.resolve(ArborMotion.viewSwitch, reduceMotion: reduceMotion), value: prefs.viewMode)
    }
}

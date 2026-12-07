import SwiftUI

/// A screen-crop area as a SwiftUI shape: its normalized vertices scaled
/// into whatever rect it's drawn in (the 9:16 canvas, a preview frame).
struct ScreenCropPolygon: Shape {
    let points: [ScreenCropPoint]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: CGPoint(x: rect.minX + first.x * rect.width, y: rect.minY + first.y * rect.height))
        for point in points.dropFirst() {
            path.addLine(to: CGPoint(x: rect.minX + point.x * rect.width, y: rect.minY + point.y * rect.height))
        }
        path.closeSubpath()
        return path
    }
}

/// Assets > Screen Crop: named layouts of areas drawn on a 9:16 canvas.
/// A layout ("Split") holds one or more named areas ("top", "bottom");
/// the Builder and the AI Wizard apply an area to a clip by its
/// "Layout/Area" name, and only that part of the clip stays visible.
struct ScreenCropsView: View {
    @Environment(\.workspacePageVisible) private var pageVisible
    @AppStorage(WizardDefaults.useScreenCropsKey) private var aiLayoutsEnabled = false
    @AppStorage(WizardDefaults.screenCropLayoutsKey) private var aiLayoutsRaw = ""
    @State private var layouts: [ScreenCropLayout] = []
    @State private var selectedName: String?
    @State private var layout = ScreenCropLayout(name: "")
    @State private var watcher: FolderWatcher?
    @State private var saveTask: Task<Void, Never>?
    @State private var refreshTask: Task<Void, Never>?
    @State private var refreshVersion = 0
    /// Layout the debounced save will write, for a flush on selection change.
    @State private var pendingSave: ScreenCropLayout?
    @State private var isSaving = false

    @State private var renamePrompt = false
    @State private var renameText = ""
    @State private var deleteTarget: String?
    @State private var operationError: String?

    var body: some View {
        HSplitView {
            layoutList
                .rememberedPaneWidth("pane.screencrops.list", min: 200, initial: 230, max: 300)
                .frame(maxHeight: .infinity)
            if showsEditor {
                ScreenCropEditor(layout: $layout, readOnly: isBuiltInSelected)
                    .frame(minWidth: 620, maxWidth: .infinity, maxHeight: .infinity)
            } else {
                screenCropEmptyState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .screenTitle("Screen Layouts", subtitle: navigationSubtitle)
        .askAI(ScreenLayoutsAssistant(), pageState: AssistantPageState(
            counts: ["saved": layouts.count, "builtIn": builtInLayouts.count, "usable": usableLayouts.count],
            flags: ["aiEnabled": aiLayoutsEnabled], values: ["selected": selectedName ?? ""]))
        .onAssistantCommand("layouts.") { command in
            switch command.actionID {
            case "layouts.new": createLayout()
            case "layouts.ai.on": aiLayoutsEnabled = true
            case "layouts.finder":
                try? FileManager.default.createDirectory(at: ScreenCropStore.directory, withIntermediateDirectories: true)
                NSWorkspace.shared.open(ScreenCropStore.directory)
            default: break
            }
        }
        .toolbar { if pageVisible { screenCropToolbarContent } }
        .alert("Rename Screen Layout", isPresented: $renamePrompt) {
            TextField("Name", text: $renameText)
            Button("Rename", action: renameSelected)
            Button("Cancel", role: .cancel) {}
        }
        .alert("Error", isPresented: Binding(
            get: { operationError != nil },
            set: { if !$0 { operationError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(operationError ?? "")
        }
        .confirmationDialog(
            "Move “\(deleteTarget ?? "layout")” to the Trash?",
            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } })
        ) {
            Button("Move to Trash", role: .destructive, action: deleteConfirmed)
            Button("Cancel", role: .cancel) { deleteTarget = nil }
        }
        .onAppear {
            try? FileManager.default.createDirectory(at: ScreenCropStore.directory,
                                                     withIntermediateDirectories: true)
            refresh()
            let watcher = FolderWatcher { refresh() }
            watcher.watch(ScreenCropStore.directory)
            self.watcher = watcher
        }
        .onDisappear {
            // Navigation may happen before the debounce fires. Write the
            // current snapshot instead of silently dropping the final edit.
            flushPendingSave()
            refreshVersion &+= 1
            refreshTask?.cancel()
            refreshTask = nil
            watcher?.stop()
            watcher = nil
            saveTask?.cancel()
        }
        .onChange(of: selectedName) { _, name in
            // A pending debounced save of the outgoing layout must land
            // before its state is replaced, or the last edit is lost.
            flushPendingSave()
            loadLayout(named: name)
        }
        .onChange(of: layout) { _, updated in
            guard updated.name == selectedName, !updated.name.isEmpty, !isBuiltInSelected else { return }
            scheduleSave(updated)
        }
    }

    /// Built-in layouts show above the saved ones; they're read-only
    /// (duplicate one to customize it).
    private var builtInLayouts: [ScreenCropLayout] {
        let shadowed = Set(layouts.map { $0.name.lowercased() })
        return ScreenCropStore.builtIn.filter { !shadowed.contains($0.name.lowercased()) }
    }

    private var isBuiltInSelected: Bool {
        selectedName.map { name in builtInLayouts.contains { $0.name == name } } ?? false
    }

    private var showsEditor: Bool {
        guard let selectedName else { return false }
        if isBuiltInSelected { return true }
        for item in layouts where item.name == selectedName { return true }
        return false
    }

    private var screenCropEmptyState: some View {
        ContentUnavailableView(
            "Select a Screen Layout",
            systemImage: "aspectratio",
            description: Text("Pick a built-in layout to see it, or create a custom one and draw named areas."))
            .frame(minWidth: 620, maxWidth: .infinity, maxHeight: .infinity)
    }

    @ToolbarContentBuilder
    private var screenCropToolbarContent: some ToolbarContent {
        ToolbarItemGroup {
            Button(action: createLayout) { ToolbarBubbleLabel(text: "New Screen Layout", systemImage: "plus") }
                .help("Create a screen layout")
            if selectedName != nil, !isBuiltInSelected {
                Label(isSaving ? "Saving…" : "Saved",
                      systemImage: isSaving ? "arrow.triangle.2.circlepath" : "checkmark")
                    .font(.caption)
                    .foregroundStyle(isSaving ? Color.secondary : Color.green)
            }
            Menu {
                aiAvailabilityMenuItems
            } label: {
                ToolbarBubbleLabel(text: "AI Availability", systemImage: "wand.and.stars")
            }
            .help("Choose which layouts the AI Wizard may use")
            Button {
                try? FileManager.default.createDirectory(at: ScreenCropStore.directory,
                                                         withIntermediateDirectories: true)
                NSWorkspace.shared.open(ScreenCropStore.directory)
            } label: {
                ToolbarBubbleLabel(text: "Show in Finder", systemImage: "folder")
            }
            .help("Reveal the layout files in Finder")
        }
    }

    @ViewBuilder
    private var aiAvailabilityMenuItems: some View {
        Toggle("Allow multi-panel layouts", isOn: $aiLayoutsEnabled)
        if aiLayoutsEnabled {
            if usableLayouts.isEmpty {
                Text("Create a layout with at least one area first.")
            } else {
                Section("Available to AI") {
                    ForEach(usableLayouts) { item in
                        Toggle(item.name, isOn: aiLayoutBinding(for: item.name))
                    }
                }
                Divider()
                Button("Allow All Layouts") {
                    setAILayoutAvailability(Set(usableLayouts.map(\.name)))
                }
                Button("Allow No Layouts") {
                    setAILayoutAvailability([])
                }
            }
        }
    }

    private var navigationSubtitle: String {
        let areaCount = layouts.reduce(0) { partial, layout in
            partial + layout.areas.count
        }
        return "\(layouts.count) layout\(layouts.count == 1 ? "" : "s") · \(areaCount) areas"
    }

    private var usableLayouts: [ScreenCropLayout] {
        (builtInLayouts + layouts).filter { !$0.areas.isEmpty }
    }

    private var aiLayoutAvailability: Set<String> {
        guard aiLayoutsEnabled else { return [] }
        let names = Set(usableLayouts.map(\.name))
        let saved = Set(aiLayoutsRaw.split(separator: ",").map(String.init))
        return saved.isEmpty ? names : names.intersection(saved)
    }

    private func aiLayoutBinding(for name: String) -> Binding<Bool> {
        Binding(
            get: { aiLayoutAvailability.contains(name) },
            set: { enabled in
                var selected = aiLayoutAvailability
                if enabled { selected.insert(name) } else { selected.remove(name) }
                setAILayoutAvailability(selected)
            }
        )
    }

    private func setAILayoutAvailability(_ selected: Set<String>) {
        WizardDefaults.setScreenCropAvailability(selected, all: usableLayouts.map(\.name))
        aiLayoutsEnabled = UserDefaults.standard.bool(forKey: WizardDefaults.useScreenCropsKey)
        aiLayoutsRaw = UserDefaults.standard.string(forKey: WizardDefaults.screenCropLayoutsKey) ?? ""
    }

    private var layoutList: some View {
        VStack(spacing: 0) {
            layoutListRows
            Divider()
            ControlGroup {
                Button("Rename", systemImage: "pencil") {
                    renameText = selectedName ?? ""
                    renamePrompt = true
                }
                .disabled(selectedName == nil || isBuiltInSelected)
                .help("Rename this layout")
                Button("Duplicate", systemImage: "plus.square.on.square") {
                    if let item = (layouts + builtInLayouts).first(where: { $0.name == selectedName }) { duplicate(item) }
                }
                .disabled(selectedName == nil)
                .help(isBuiltInSelected ? "Add this library layout to your saved layouts, where the wizards and the Builder offer it" : "Duplicate this layout")
                Button("Delete", systemImage: "trash", role: .destructive) { deleteTarget = selectedName }
                    .disabled(selectedName == nil || isBuiltInSelected)
                    .help("Move this layout to the Trash")
            }
            .labelStyle(.iconOnly)
            .padding(Theme.spaceS)
        }
    }

    private var layoutListRows: some View {
        List(selection: $selectedName) {
            Section("Saved") {
                if layouts.isEmpty {
                    Text("None yet — click + to draw one, or duplicate a library layout.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(layouts) { item in
                    layoutRow(item, builtIn: false)
                }
            }
            // Offered by the wizards and the Builder only once duplicated.
            Section("Library") {
                ForEach(builtInLayouts) { item in
                    layoutRow(item, builtIn: true)
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func layoutRow(_ item: ScreenCropLayout, builtIn: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.name)
            Text(item.areas.isEmpty ? "No areas yet"
                 : item.areas.map(\.name).joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .tag(item.name)
        .contextMenu {
            if !builtIn {
                Button("Rename…") {
                    renameText = item.name
                    selectedName = item.name
                    renamePrompt = true
                }
            }
            Button(builtIn ? "Duplicate as Custom" : "Duplicate") { duplicate(item) }
            if !builtIn {
                Divider()
                Button("Move to Trash…", role: .destructive) { deleteTarget = item.name }
            }
        }
    }

    private func refresh() {
        refreshTask?.cancel()
        refreshVersion &+= 1
        let version = refreshVersion
        refreshTask = Task {
            let listed = await Task.detached(priority: .userInitiated) {
                ScreenCropStore.list()
            }.value
            guard !Task.isCancelled, version == refreshVersion else { return }
            layouts = listed
            if let selectedName, let match = layouts.first(where: { $0.name == selectedName }) {
                // Keep unsaved local edits over a stale disk read.
                if layout.name != selectedName { layout = match }
            } else if !isBuiltInSelected {
                selectedName = layouts.first?.name ?? builtInLayouts.first?.name
            }
            refreshTask = nil
        }
    }

    private func loadLayout(named name: String?) {
        guard let name else { return }
        for candidate in layouts + builtInLayouts where candidate.name == name {
            layout = candidate
            return
        }
    }

    /// Write the layout a pending `scheduleSave` was about to write.
    private func flushPendingSave() {
        guard let pending = pendingSave else { return }
        saveTask?.cancel()
        pendingSave = nil
        isSaving = false
        do {
            try ScreenCropStore.save(pending)
            if let index = layouts.firstIndex(where: { $0.name == pending.name }) {
                layouts[index] = pending
            }
        } catch {
            operationError = error.userMessage
        }
    }

    private func scheduleSave(_ updated: ScreenCropLayout) {
        saveTask?.cancel()
        pendingSave = updated
        isSaving = true
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            pendingSave = nil
            do {
                try ScreenCropStore.save(updated)
                if let index = layouts.firstIndex(where: { $0.name == updated.name }) {
                    layouts[index] = updated
                }
            } catch {
                operationError = error.userMessage
            }
            isSaving = false
        }
    }

    private func createLayout() {
        let name = ScreenCropStore.uniqueName(base: "Screen Layout")
        let created = ScreenCropLayout(name: name)
        do {
            try ScreenCropStore.save(created)
            refresh()
            selectedName = name
            layout = created
        } catch {
            operationError = error.userMessage
        }
    }

    private func duplicate(_ item: ScreenCropLayout) {
        var copy = item
        copy.name = ScreenCropStore.uniqueName(base: item.name)
        do {
            try ScreenCropStore.save(copy)
            refresh()
            selectedName = copy.name
        } catch {
            operationError = error.userMessage
        }
    }

    private func renameSelected() {
        guard let selectedName else { return }
        do {
            let final = try ScreenCropStore.rename(selectedName, to: renameText)
            refresh()
            self.selectedName = final
        } catch {
            operationError = error.userMessage
        }
    }

    private func deleteConfirmed() {
        guard let target = deleteTarget else { return }
        do {
            try ScreenCropStore.delete(name: target)
            if selectedName == target { selectedName = nil }
            refresh()
        } catch {
            operationError = error.userMessage
        }
        deleteTarget = nil
    }
}

/// The 9:16 drawing canvas plus the area list. Click to place vertices
/// (straight lines); click the first point, double-click, or press Return
/// to close. Points near the canvas edge snap to it, and a shape that
/// starts on one edge and reaches another closes itself along the border.
/// Drag a vertex of the selected area to adjust it.
struct ScreenCropEditor: View {
    @Binding var layout: ScreenCropLayout
    /// Built-in layouts are shown but not editable.
    var readOnly = false

    @State private var drawing: [ScreenCropPoint] = []
    @State private var hoverPoint: CGPoint?
    @State private var selectedArea: String?
    @State private var dragging: (area: Int, vertex: Int)?
    @State private var lastClick: (time: Date, location: CGPoint)?
    @State private var drawMode = false
    @FocusState private var canvasFocused: Bool

    /// Vertices closer than this (points) to an edge snap onto it; clicks
    /// this close to the first vertex close the shape.
    private static let snapDistance: CGFloat = 12

    var body: some View {
        VStack(spacing: 0) {
            modeBar
            Divider()
            HStack(spacing: 0) {
                GeometryReader { geo in
                    let frame = fittedFrame(in: geo.size)
                    let origin = CGPoint(x: (geo.size.width - frame.width) / 2,
                                         y: (geo.size.height - frame.height) / 2)
                    canvas(size: frame)
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: origin.x, y: origin.y)
                }
                .padding(Theme.spaceL)
                .background(Color(nsColor: .underPageBackgroundColor))

                Divider()

                sidePanel
                    .frame(width: 250)
            }
        }
    }

    private var modeBar: some View {
        HStack(spacing: 8) {
            if drawing.isEmpty {
                Label(drawMode ? "Draw mode" : "Select mode",
                      systemImage: drawMode ? "pencil.tip" : "cursorarrow")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Label("\(drawing.count) point\(drawing.count == 1 ? "" : "s") placed",
                      systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !readOnly {
                Menu("Add Preset", systemImage: "rectangle.split.3x1") {
                    Button("Full Frame") {
                        addPresetArea(baseName: "Full Frame", x: 0, y: 0, width: 1, height: 1)
                    }
                    Button("Top Half") {
                        addPresetArea(baseName: "Top", x: 0, y: 0, width: 1, height: 0.5)
                    }
                    Button("Bottom Half") {
                        addPresetArea(baseName: "Bottom", x: 0, y: 0.5, width: 1, height: 0.5)
                    }
                    Button("Left Half") {
                        addPresetArea(baseName: "Left", x: 0, y: 0, width: 0.5, height: 1)
                    }
                    Button("Right Half") {
                        addPresetArea(baseName: "Right", x: 0.5, y: 0, width: 0.5, height: 1)
                    }
                }
                .controlSize(.small)
                .help("Add a basic rectangular area without drawing on the canvas")
                Toggle("Draw area", isOn: $drawMode)
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .help("Every click adds a point instead of selecting an existing area")
                if !drawing.isEmpty {
                    Button("Undo Point", systemImage: "arrow.uturn.backward") {
                        drawing.removeLast()
                    }
                    .controlSize(.small)
                    Button("Finish", systemImage: "checkmark") {
                        closeDrawing()
                    }
                    .controlSize(.small)
                    .disabled(drawing.count < 3)
                    Button("Cancel", systemImage: "xmark") {
                        drawing = []
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, Theme.spaceM)
        .padding(.vertical, Theme.spaceS)
    }

    // MARK: - Canvas

    private func fittedFrame(in size: CGSize) -> CGSize {
        let scale = min(size.width / 9, size.height / 16)
        return CGSize(width: scale * 9, height: scale * 16)
    }

    private func canvas(size: CGSize) -> some View {
        let rect = CGRect(origin: .zero, size: size)
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(Color(white: 0.12))
            // Thirds guides — the same grid the render composes on.
            Path { path in
                for fraction in [1.0 / 3, 2.0 / 3] {
                    path.move(to: CGPoint(x: size.width * fraction, y: 0))
                    path.addLine(to: CGPoint(x: size.width * fraction, y: size.height))
                    path.move(to: CGPoint(x: 0, y: size.height * fraction))
                    path.addLine(to: CGPoint(x: size.width, y: size.height * fraction))
                }
                path.move(to: CGPoint(x: 0, y: size.height / 2))
                path.addLine(to: CGPoint(x: size.width, y: size.height / 2))
            }
            .stroke(.white.opacity(0.08), lineWidth: 1)

            ForEach(layout.areas) { area in
                let selected = area.name == selectedArea
                ScreenCropPolygon(points: area.points)
                    .fill(selected ? Color.accentColor.opacity(0.4) : Color.accentColor.opacity(0.2))
                ScreenCropPolygon(points: area.points)
                    .stroke(selected ? Color.accentColor : Color.accentColor.opacity(0.7),
                            lineWidth: selected ? 2 : 1.5)
                let center = centroid(of: area.points, in: rect)
                Text(area.name)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: Theme.chipRadius))
                    .foregroundStyle(.white)
                    .position(center)
                    .allowsHitTesting(false)
                if selected {
                    ForEach(area.points.indices, id: \.self) { index in
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 10, height: 10)
                            .overlay(Circle().stroke(.white, lineWidth: 1))
                            .position(canvasPoint(area.points[index], in: rect))
                            .allowsHitTesting(false)
                    }
                }
            }

            if !drawing.isEmpty {
                Path { path in
                    path.move(to: canvasPoint(drawing[0], in: rect))
                    for point in drawing.dropFirst() {
                        path.addLine(to: canvasPoint(point, in: rect))
                    }
                    if let hoverPoint {
                        path.addLine(to: hoverPoint)
                    }
                }
                .stroke(Color.yellow, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [6, 4]))
                ForEach(drawing.indices, id: \.self) { index in
                    Circle()
                        .fill(index == 0 ? Color.yellow : Color.white)
                        .frame(width: index == 0 ? 14 : 8, height: index == 0 ? 14 : 8)
                        .position(canvasPoint(drawing[index], in: rect))
                        .allowsHitTesting(false)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.mediaRadius))
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let location): hoverPoint = location
            case .ended: hoverPoint = nil
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard !readOnly else { return }
                    if dragging == nil, drawing.isEmpty,
                       abs(value.translation.width) + abs(value.translation.height) > 3 {
                        dragging = vertex(at: value.startLocation, in: rect)
                    }
                    if let dragging {
                        moveVertex(dragging, to: value.location, in: rect)
                    }
                }
                .onEnded { value in
                    canvasFocused = true
                    guard !readOnly else { return }
                    if dragging != nil {
                        dragging = nil
                        return
                    }
                    guard abs(value.translation.width) + abs(value.translation.height) <= 4 else { return }
                    handleClick(at: value.location, in: rect)
                }
        )
        .focusable()
        .focused($canvasFocused)
        .focusEffectDisabled()
        .onKeyPress(.escape) {
            guard !drawing.isEmpty else { return .ignored }
            drawing = []
            return .handled
        }
        .onKeyPress(.return) {
            guard drawing.count >= 3 else { return .ignored }
            closeDrawing()
            return .handled
        }
        .onDeleteCommand {
            if !drawing.isEmpty {
                drawing.removeLast()
            } else if let selectedArea {
                removeArea(named: selectedArea)
            }
        }
        .help(drawing.isEmpty
              ? "Click to start drawing an area; click inside an area to select it"
              : "Click to add a corner · click the first point, double-click, or press Return to close · Esc cancels")
    }

    // MARK: - Side panel

    private var sidePanel: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            Text(layout.name)
                .font(.headline)
                .lineLimit(1)
            if readOnly {
                Label("Built-in layout — duplicate it (right-click in the list) to customize.",
                      systemImage: "lock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(drawing.isEmpty
                 ? "Click the canvas to start an area. Straight lines only; edges snap to the border, and a shape that starts and ends on the border closes along it."
                 : "\(drawing.count) point\(drawing.count == 1 ? "" : "s") placed — click the first point, double-click, or press Return to close. Esc cancels, Delete removes the last point.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            SectionLabel("Areas")
            if layout.areas.isEmpty {
                Text("None yet")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            List(selection: $selectedArea) {
                ForEach(layout.areas.indices, id: \.self) { index in
                    let area = layout.areas[index]
                    VStack(alignment: .leading, spacing: 2) {
                        TextField("Area name", text: Binding(
                            get: { layout.areas[safe: index]?.name ?? "" },
                            set: { renameArea(at: index, to: $0) }))
                            .textFieldStyle(.plain)
                            .font(.callout.weight(.medium))
                            .disabled(readOnly)
                        Picker(selection: $layout.areas[index].role) {
                            Text("By order").lineLimit(1).fixedSize().tag(ScreenCropArea.Role?.none)
                            ForEach(ScreenCropArea.Role.allCases, id: \.self) { role in
                                Text(role.label).lineLimit(1).fixedSize().tag(Optional(role))
                            }
                        } label: {
                            Text("Role").lineLimit(1).fixedSize()
                        }
                        .controlSize(.small).disabled(readOnly)
                        Text(area.summary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        Text("Use as: \(ScreenCropStore.reference(layout: layout.name, area: area.name))")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .textSelection(.enabled)
                    }
                    .tag(area.name)
                    .contextMenu {
                        if !readOnly {
                            Button("Delete Area", role: .destructive) { removeArea(named: area.name) }
                        }
                    }
                }
            }
            .listStyle(.inset)

            if !readOnly, let selectedArea, layout.areas.contains(where: { $0.name == selectedArea }) {
                Button("Delete “\(selectedArea)”", role: .destructive) {
                    removeArea(named: selectedArea)
                }
                .controlSize(.small)
            }
        }
        .padding(Theme.spaceM)
    }

    // MARK: - Geometry

    private func canvasPoint(_ point: ScreenCropPoint, in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + point.x * rect.width, y: rect.minY + point.y * rect.height)
    }

    private func centroid(of points: [ScreenCropPoint], in rect: CGRect) -> CGPoint {
        guard !points.isEmpty else { return .zero }
        let x = points.reduce(0) { $0 + $1.x } / Double(points.count)
        let y = points.reduce(0) { $0 + $1.y } / Double(points.count)
        return CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
    }

    /// Canvas location → normalized point, snapped to the border when close.
    private func normalized(_ location: CGPoint, in rect: CGRect) -> ScreenCropPoint {
        var x = (location.x - rect.minX) / rect.width
        var y = (location.y - rect.minY) / rect.height
        let snapX = Self.snapDistance / rect.width
        let snapY = Self.snapDistance / rect.height
        if x < snapX { x = 0 } else if x > 1 - snapX { x = 1 }
        if y < snapY { y = 0 } else if y > 1 - snapY { y = 1 }
        return ScreenCropPoint(x: x, y: y)
    }

    private func vertex(at location: CGPoint, in rect: CGRect) -> (area: Int, vertex: Int)? {
        guard let selectedArea,
              let areaIndex = layout.areas.firstIndex(where: { $0.name == selectedArea }) else { return nil }
        for (index, point) in layout.areas[areaIndex].points.enumerated() {
            let canvas = canvasPoint(point, in: rect)
            if hypot(canvas.x - location.x, canvas.y - location.y) <= Self.snapDistance {
                return (areaIndex, index)
            }
        }
        return nil
    }

    private func moveVertex(_ target: (area: Int, vertex: Int), to location: CGPoint, in rect: CGRect) {
        guard layout.areas.indices.contains(target.area),
              layout.areas[target.area].points.indices.contains(target.vertex) else { return }
        layout.areas[target.area].points[target.vertex] = normalized(location, in: rect)
    }

    // MARK: - Drawing

    private func handleClick(at location: CGPoint, in rect: CGRect) {
        let now = Date()
        let isDoubleClick = lastClick.map {
            now.timeIntervalSince($0.time) < 0.35
                && hypot($0.location.x - location.x, $0.location.y - location.y) < 6
        } ?? false
        lastClick = (now, location)
        let point = normalized(location, in: rect)

        if drawing.isEmpty {
            if !drawMode, let hit = layout.areas.last(where: { $0.contains(x: point.x, y: point.y) }) {
                selectedArea = hit.name
                return
            }
            selectedArea = nil
            drawing = [point]
            return
        }

        // Closing: back on the first point, a double-click, or — when the
        // shape started on the border and just reached it again — along
        // the border itself.
        let first = canvasPoint(drawing[0], in: rect)
        if drawing.count >= 3, hypot(first.x - location.x, first.y - location.y) <= Self.snapDistance {
            closeDrawing()
            return
        }
        if isDoubleClick {
            if drawing.count >= 3 { closeDrawing() }
            return
        }
        drawing.append(point)
        if point.onBorder, drawing[0].onBorder, drawing.count >= 2,
           !(drawing.count == 2 && sameEdge(drawing[0], point)) {
            closeAlongBorder()
        }
    }

    private func sameEdge(_ a: ScreenCropPoint, _ b: ScreenCropPoint) -> Bool {
        (a.x == 0 && b.x == 0) || (a.x == 1 && b.x == 1) || (a.y == 0 && b.y == 0) || (a.y == 1 && b.y == 1)
    }

    private func closeDrawing() {
        guard drawing.count >= 3 else { return }
        commit(drawing)
    }

    /// Position along the perimeter, 0…4: top edge 0→1, right 1→2,
    /// bottom 2→3, left 3→4 (clockwise from the top-left corner).
    private func perimeterPosition(_ point: ScreenCropPoint) -> Double {
        if point.y == 0 { return point.x }
        if point.x == 1 { return 1 + point.y }
        if point.y == 1 { return 2 + (1 - point.x) }
        return 3 + (1 - point.y)
    }

    private func perimeterPoint(_ position: Double) -> ScreenCropPoint {
        let t = position.truncatingRemainder(dividingBy: 4)
        switch t {
        case ..<1: return ScreenCropPoint(x: t, y: 0)
        case ..<2: return ScreenCropPoint(x: 1, y: t - 1)
        case ..<3: return ScreenCropPoint(x: 1 - (t - 2), y: 1)
        default: return ScreenCropPoint(x: 0, y: 1 - (t - 3))
        }
    }

    /// The shape reached the border again: walk the border from the last
    /// point back to the first, taking the shorter way round, adding the
    /// corners passed on the way.
    private func closeAlongBorder() {
        guard let start = drawing.first, let end = drawing.last else { return }
        let from = perimeterPosition(end)
        let to = perimeterPosition(start)
        let clockwise = (to - from + 4).truncatingRemainder(dividingBy: 4)
        let counter = 4 - clockwise
        var corners: [ScreenCropPoint] = []
        if clockwise <= counter {
            var position = ceil(from)
            if position == from { position += 1 }
            while position < from + clockwise {
                corners.append(perimeterPoint(position))
                position += 1
            }
        } else {
            var position = floor(from)
            if position == from { position -= 1 }
            while position > from - counter {
                corners.append(perimeterPoint(position + 4))
                position -= 1
            }
        }
        var points = drawing + corners
        // Drop a duplicate closing vertex if a corner landed on the start.
        if let last = points.last, last == start, points.count > 3 { points.removeLast() }
        guard points.count >= 3 else { drawing = []; return }
        commit(points)
    }

    private func commit(_ points: [ScreenCropPoint]) {
        var index = layout.areas.count + 1
        var name = "Area \(index)"
        while layout.areas.contains(where: { $0.name == name }) {
            index += 1
            name = "Area \(index)"
        }
        layout.areas.append(ScreenCropArea(name: name, points: points))
        drawing = []
        selectedArea = name
    }

    private func addPresetArea(baseName: String, x: Double, y: Double, width: Double, height: Double) {
        var index = 1
        var name = baseName
        while layout.areas.contains(where: { $0.name == name }) {
            index += 1
            name = "\(baseName) \(index)"
        }
        layout.areas.append(ScreenCropArea(
            name: name,
            points: [
                ScreenCropPoint(x: x, y: y),
                ScreenCropPoint(x: x + width, y: y),
                ScreenCropPoint(x: x + width, y: y + height),
                ScreenCropPoint(x: x, y: y + height),
            ]
        ))
        drawing = []
        drawMode = false
        selectedArea = name
    }

    private func renameArea(at index: Int, to raw: String) {
        guard layout.areas.indices.contains(index) else { return }
        // The name is part of the "Layout/Area" reference: keep it
        // reference-safe (no slashes) and unique within the layout.
        var name = raw.replacingOccurrences(of: "/", with: "-")
        if name.isEmpty { name = "Area" }
        let collides = layout.areas.enumerated().contains { $0.offset != index && $0.element.name == name }
        if collides { return }
        let wasSelected = selectedArea == layout.areas[index].name
        layout.areas[index].name = name
        if wasSelected { selectedArea = name }
    }

    private func removeArea(named name: String) {
        layout.areas.removeAll { $0.name == name }
        if selectedArea == name { selectedArea = nil }
    }
}

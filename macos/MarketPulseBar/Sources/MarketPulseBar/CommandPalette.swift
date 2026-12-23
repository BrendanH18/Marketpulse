import Accessibility
import AppKit
import SwiftUI

/// What the command palette is showing. Held by the window's draft, and apart from it, so that opening the
/// palette and typing in it redraw the palette alone.
final class PaletteDraft: ObservableObject {
  @Published private(set) var isOpen = false
  @Published var typed = "" { didSet { if typed != oldValue { search() } } }
  @Published private(set) var sections: [PaletteSection] = []
  @Published private(set) var selection: String?
  /// Goes up when a key moves the selection, which then has to be on screen.
  @Published private(set) var moves = 0

  private var catalog: PaletteCatalog?
  private var recent: [String] = []
  /// Where the pointer was when the list last changed: a row that comes to lie under it isn't pointed at.
  private var pointer = CGPoint.zero
  /// What had the keyboard's focus before, and gets it back.
  private weak var window: NSWindow?
  private weak var focus: NSView?
  private var announcement: Task<Void, Never>?

  private var items: [PaletteItem] { sections.flatMap(\.items) }
  var selected: PaletteItem? { items.first { $0.id == selection } }

  @MainActor func open(_ catalog: PaletteCatalog) {
    guard !isOpen else { return }
    window = NSApp.keyWindow
    var responder: AnyObject? = window?.firstResponder
    // A field lends its focus to the window's one text editor while it's typed in.
    if let editor = responder as? NSText, editor.isFieldEditor { responder = editor.delegate }
    focus = responder as? NSView
    recent = catalog.remembers ? UserDefaults.standard.stringArray(forKey: PaletteRecents.key) ?? [] : []
    self.catalog = catalog
    typed = ""
    search()
    isOpen = true
  }

  /// The portfolio changed under the open palette.
  func update(_ catalog: PaletteCatalog) {
    guard isOpen else { return }
    self.catalog = catalog
    let selection = selection
    search()
    if items.contains(where: { $0.id == selection }) { self.selection = selection }
  }

  @MainActor func close() {
    guard isOpen else { return }
    isOpen = false
    announcement?.cancel()
    catalog = nil
    let (window, focus) = (window, focus)
    // Once the field has gone, and the focus with it.
    DispatchQueue.main.async {
      if let focus, let window, focus.window === window { window.makeFirstResponder(focus) }
    }
  }

  /// Keeps `item` for Recent.
  func remember(_ item: PaletteItem) {
    guard let catalog, catalog.remembers, catalog.lists(item.id) else { return }
    UserDefaults.standard.set(PaletteRecents.adding(item.id, to: recent), forKey: PaletteRecents.key)
  }

  func move(_ step: Int) {
    let ids = items.map(\.id)
    guard !ids.isEmpty else { return }
    let index = selection.flatMap { ids.firstIndex(of: $0) } ?? 0
    selection = ids[min(max(index + step, 0), ids.count - 1)]
    moves += 1
    pointer = NSEvent.mouseLocation
    announce(selected?.spoken, after: 0)
  }

  func point(at id: String) {
    guard selection != id, NSEvent.mouseLocation != pointer else { return }
    selection = id
  }

  private func search() {
    sections = catalog?.sections(for: typed, recent: recent) ?? []
    selection = items.first?.id
    pointer = NSEvent.mouseLocation
    let count = items.count
    let results =
      switch count {
      case 0: String(localized: "No results")
      case 1: String(localized: "1 result")
      default: String(localized: "\(count) results")
      }
    announce([results, selected?.spoken].compactMap { $0 }.joined(separator: ". "), after: 0.6)
  }

  /// The field keeps the focus while the selection moves, so VoiceOver has to be told. `seconds` lets it
  /// finish reading the letters being typed.
  private func announce(_ text: String?, after seconds: Double) {
    announcement?.cancel()
    guard let text, NSWorkspace.shared.isVoiceOverEnabled else { return }
    announcement = Task {
      try? await Task.sleep(for: .seconds(seconds))
      guard !Task.isCancelled else { return }
      var spoken = AttributedString(text)
      spoken.accessibilitySpeechAnnouncementPriority = .high
      AccessibilityNotification.Announcement(spoken).post()
    }
  }
}

/// ⌘K: one field that finds a workspace, a holding, an account or an entry, and does what the menus do. It
/// lies over the window without dimming it. A click beside it or Escape closes it.
struct CommandPalette: View {
  let model: StatusModel
  let window: PortfolioWindowDraft
  @ObservedObject var palette: PaletteDraft
  let catalog: @MainActor () -> PaletteCatalog
  static let width: CGFloat = 556
  private static let top: CGFloat = 112
  private static let margin: CGFloat = 24

  var body: some View {
    if palette.isOpen {
      GeometryReader { geometry in
        ZStack(alignment: .top) {
          Color.clear.contentShape(Rectangle()).onTapGesture { palette.close() }.accessibilityHidden(true)
          PalettePanel(
            model: model, palette: palette, limit: geometry.size.height - Self.top - Self.margin, catalog: catalog,
            run: run
          )
          .frame(width: min(Self.width, geometry.size.width - 2 * Self.margin))
          .padding(.top, Self.top)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      }.ignoresSafeArea()
    }
  }

  private func run(_ item: PaletteItem) {
    palette.remember(item)
    palette.close()
    // After the palette is gone: a file panel stops everything else while it's open.
    DispatchQueue.main.async { item.action(model, window) }
  }
}

private struct PalettePanel: View {
  /// Followed only for `Key`: it publishes several times per refresh.
  @ObservedObject var model: StatusModel
  @ObservedObject var palette: PaletteDraft
  /// The tallest it can be.
  let limit: CGFloat
  let catalog: @MainActor () -> PaletteCatalog
  let run: (PaletteItem) -> Void
  @FocusState private var focused: Bool

  private static let fieldHeight: CGFloat = 58

  /// What the list is made from.
  private struct Key: Equatable {
    let versions: [Int]
    let flags: [Bool]
  }

  var body: some View {
    let key = Key(
      versions: [model.ledgerVersion, model.valuesVersion],
      flags: [model.canEdit, model.demo, model.status?.privacy ?? false, model.canEnterDemo])
    VStack(spacing: 0) {
      field
      Hairline(color: Studio.panelLine).padding(.horizontal, 8)
      if palette.sections.isEmpty {
        nothing
      } else {
        PaletteList(palette: palette, limit: limit - Self.fieldHeight - 1, run: run)
      }
    }
    .foregroundStyle(Studio.text)
    // On the panel's shape alone: over all of it, the selected row would have a shadow too.
    .background { shape.fill(Studio.panel).shadow(color: .black.opacity(0.28), radius: 28, y: 14) }
    .overlay { shape.strokeBorder(Studio.panelLine) }
    // Clicks in the gaps between rows stay in the panel.
    .contentShape(shape).onTapGesture {}
    .accessibilityElement(children: .contain).accessibilityLabel("Find anything").accessibilityAddTraits(.isModal)
    .onChange(of: key) { _, _ in palette.update(catalog()) }
  }

  private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 18, style: .continuous) }

  private var field: some View {
    HStack(spacing: 12) {
      Image(systemName: "magnifyingglass").font(.system(size: 18)).foregroundStyle(Studio.muted)
        .accessibilityHidden(true)
      TextField("Find anything", text: $palette.typed, prompt: Text(prompt).foregroundStyle(Studio.muted))
        .textFieldStyle(.plain).font(.system(size: 20)).focused($focused)
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(.upArrow) { move(-1) }
        // There's nowhere else to go, and what's under the palette isn't in reach.
        .onKeyPress(.tab) { .handled }
        .onSubmit { if let item = palette.selected { run(item) } }
        .onExitCommand { palette.close() }
        // On the field itself, which can be made again before it has the focus.
        .task { await $focused.take() }
        .modifier(FieldHeight(23, focused: $focused))
    }
    .padding(.horizontal, 22).frame(height: Self.fieldHeight)
    // Return, and a click on the panel, take the focus off the field.
    .onChange(of: focused) { _, now in
      if !now { DispatchQueue.main.async { focused = palette.isOpen } }
    }
  }

  private var prompt: String {
    model.canEdit ? String(localized: "Search, or type “buy 10 xeqt 35.10”") : String(localized: "Search")
  }

  private var nothing: some View {
    // A verb, but with something in it that isn't a symbol, an account or a number.
    let entry =
      model.canEdit
      && palette.typed.split(separator: " ").first.map {
        TypedEntry.parse(String($0), accounts: [], symbols: []).isEmpty
      } == false
    return VStack(alignment: .leading, spacing: 4) {
      Text(
        entry
          ? String(localized: "That isn't a whole transaction yet.")
          : String(localized: "Nothing matches “\(palette.typed.trimmingCharacters(in: .whitespaces))”.")
      )
      .font(Studio.body)
      Text(
        entry
          ? String(localized: "Try “buy 10 xeqt 35.10” or “deposit 500 in tfsa”.")
          : String(localized: "Try a symbol, an account or what you want to do.")
      )
      .font(Studio.detail).foregroundStyle(Studio.muted)
    }
    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 22).padding(.vertical, 16)
    .accessibilityElement(children: .combine)
  }

  private func move(_ step: Int) -> KeyPress.Result {
    palette.move(step)
    return .handled
  }
}

private struct PaletteList: View {
  @ObservedObject var palette: PaletteDraft
  let limit: CGFloat
  let run: (PaletteItem) -> Void

  private static let row: CGFloat = 36
  private static let heading: CGFloat = 30
  private static let padding: CGFloat = 8
  private static let top = "top"

  /// Its rows are all as high as each other, so it's as tall as they are without measuring them.
  private var height: CGFloat {
    let rows = palette.sections.reduce(0) { $0 + $1.items.count }
    let content = CGFloat(rows) * Self.row + CGFloat(palette.sections.count) * (Self.heading + Self.padding)
    return min(content, limit)
  }

  var body: some View {
    ScrollViewReader { scroll in
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          Color.clear.frame(height: 0).id(Self.top)
          ForEach(palette.sections) { section in
            if section.id != palette.sections.first?.id { Hairline(color: Studio.panelLine) }
            Text(verbatim: section.title).font(Studio.caption).foregroundStyle(Studio.muted)
              .padding(.horizontal, 14).padding(.top, 6)
              .frame(height: section.id == palette.sections.first?.id ? Self.heading : Self.heading - 1)
              .accessibilityAddTraits(.isHeader)
            ForEach(section.items) { item in
              PaletteRow(item: item, selected: item.id == palette.selection, height: Self.row) { run(item) }
                .onContinuousHover { phase in
                  if case .active = phase { palette.point(at: item.id) }
                }
                .id(item.id)
            }
            Color.clear.frame(height: Self.padding)
          }
        }.padding(.horizontal, 8)
      }
      .scrollBounceBehavior(.basedOnSize)
      .frame(height: height)
      .onChange(of: palette.moves) { _, _ in
        // The first row brings its heading with it.
        let first = palette.selection == palette.sections.first?.items.first?.id
        scroll.scrollTo(first ? Self.top : palette.selection)
      }
      .onChange(of: palette.typed) { _, _ in scroll.scrollTo(Self.top) }
    }
  }
}

private struct PaletteRow: View {
  let item: PaletteItem
  let selected: Bool
  let height: CGFloat
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 0) {
        Image(systemName: item.icon).font(.system(size: 13)).ink(Studio.muted).frame(width: 18)
          .padding(.trailing, 12)
        Text(verbatim: item.title).ink(Studio.text).layoutPriority(1)
        if !item.detail.isEmpty {
          Text(verbatim: item.detail).ink(Studio.muted).truncationMode(.tail).padding(.leading, 10)
        }
        Spacer(minLength: 12)
        if let trailing = item.trailing {
          Text(verbatim: trailing.text).monospacedDigit().ink(tint(trailing)).layoutPriority(2)
        }
      }
      .font(Studio.body).lineLimit(1)
      .padding(.horizontal, 14).frame(height: height)
      .environment(\.backgroundProminence, selected ? .increased : .standard)
      .background(
        selected ? Color(nsColor: .selectedContentBackgroundColor) : Color.clear,
        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).focusable(false)
    .accessibilityLabel(item.spoken).accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func tint(_ trailing: PaletteItem.Trailing) -> Color {
    switch trailing {
    case .figure: Studio.text
    case .shortcut: Studio.muted
    case .flag: Studio.caution
    }
  }
}

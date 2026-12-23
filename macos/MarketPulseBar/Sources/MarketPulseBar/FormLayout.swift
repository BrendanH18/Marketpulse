import Accessibility
import SwiftUI

// The pieces every form is made of (docs/design.md, "Forms"):
//
//   SheetLayout(title: String(localized: "New account"), model: model) {
//     FormGroup {
//       FormRow(String(localized: "Name"), note: problem.map(FormNote.problem)) {
//         FormText(String(localized: "Name"), text: $draft.name)
//       }
//     }
//   } buttons: {
//     FormButtons(String(localized: "Create account"), model: model, save: save)
//   }
//
// The fields' names stand in one column and the fields in another. Figures are on the right, so they line up
// over the total.

/// A sheet with a title, its fields, what went wrong and its buttons.
struct SheetLayout<Content: View, Buttons: View>: View {
  let title: String
  let subtitle: String?
  @ObservedObject var model: StatusModel
  private let content: Content
  private let buttons: Buttons

  /// `subtitle` is for what a person has to know before filling anything in, not for repeating the title.
  init(
    title: String, subtitle: String? = nil, model: StatusModel, @ViewBuilder content: () -> Content,
    @ViewBuilder buttons: () -> Buttons
  ) {
    self.title = title
    self.subtitle = subtitle
    self.model = model
    self.content = content()
    self.buttons = buttons()
  }

  init(title: String, subtitle: String? = nil, model: StatusModel, @ViewBuilder content: () -> Content)
  where Buttons == EmptyView {
    self.init(title: title, subtitle: subtitle, model: model, content: content, buttons: { EmptyView() })
  }

  var body: some View {
    BoundedPanel(reservedHeight: 120) {
      VStack(alignment: .leading, spacing: 20) {
        VStack(alignment: .leading, spacing: 6) {
          Text(verbatim: title).font(Studio.sectionTitle).accessibilityAddTraits(.isHeader)
          if let subtitle {
            Text(verbatim: subtitle).font(Studio.detail).foregroundStyle(Studio.muted)
          }
        }
        content
        // By the button that was pressed, where the reader is looking.
        if let error = model.operationError { FormMessage(error, tint: Studio.loss) }
        buttons
      }
      .font(Studio.body).fixedSize(horizontal: false, vertical: true)
      .padding(Studio.margin).frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(Studio.text)
    }
    .frame(width: 500)
    .background(Studio.background)
    .interactiveDismissDisabled(model.saving)
    .onAppear { model.operationError = nil }
    .onDisappear { model.operationError = nil }
  }
}

/// Fields that belong together. There's more room between two groups than between two fields.
struct FormGroup<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 10) { content }
      .textFieldStyle(.roundedBorder)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// The line under a field.
enum FormNote: Equatable {
  /// Help, or what the app makes of what was typed.
  case help(String)
  /// Worth a look, though it can be saved.
  case caution(String)
  /// What has to change first.
  case problem(String)

  /// Under a number: why it can't be read, else what's wrong with it, else how it's read when that isn't
  /// plain from what was typed, else `help`.
  static func number(_ text: String, problem: String? = nil, else note: FormNote? = nil) -> FormNote? {
    let hint = NumberInput.hint(text)
    if let hint, NumberInput.parse(text) == nil { return .problem(hint) }
    return problem.map(FormNote.problem) ?? hint.map(FormNote.help) ?? note
  }

  var text: String {
    switch self {
    case .help(let text), .caution(let text), .problem(let text): text
    }
  }

  var tint: Color {
    switch self {
    case .help: Studio.muted
    case .caution: Studio.caution
    case .problem: Studio.loss
    }
  }
}

private struct FormNamesKey: EnvironmentKey {
  static let defaultValue: CGFloat = 124
}

extension EnvironmentValues {
  /// How wide the column of names is: room for a sheet's longest ones, in French on two lines.
  var formNames: CGFloat {
    get { self[FormNamesKey.self] }
    set { self[FormNamesKey.self] = newValue }
  }
}

/// A field with its name before it and a line under it. A box to check says its own name: give it "".
struct FormRow<Field: View>: View {
  @Environment(\.formNames) private var names
  let name: String
  /// The tooltip, for what most people don't need to read.
  let about: String?
  let note: FormNote?
  private let field: Field

  init(_ name: String, about: String? = nil, note: FormNote? = nil, @ViewBuilder field: () -> Field) {
    self.name = name
    self.about = about
    self.note = note
    self.field = field()
  }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      // The field says its own name to VoiceOver.
      Text(verbatim: name).foregroundStyle(Studio.muted).frame(width: names, alignment: .leading)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 5) {
        HStack(alignment: .firstTextBaseline, spacing: 8) { field }
        if let note {
          Text(verbatim: note.text).font(Studio.note).foregroundStyle(note.tint).textSelection(.enabled)
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
    .contentShape(Rectangle()).help(about ?? "")
  }
}

/// A line of text to fill in.
struct FormText: View {
  let name: String
  @Binding var text: String
  let prompt: String

  init(_ name: String, text: Binding<String>, prompt: String = "") {
    self.name = name
    _text = text
    self.prompt = prompt
  }

  var body: some View {
    // Without a prompt of its own, a field that's empty shows its name again.
    TextField(name, text: $text, prompt: Text(verbatim: prompt)).fieldEdge().accessibilityLabel(name)
  }
}

extension View {
  /// The edge of what's typed in: the system's own is too faint to find on the window's background.
  func fieldEdge() -> some View {
    overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Studio.rule).allowsHitTesting(false) }
  }

  /// A date picker as a field like the others, with its own stepper beside it, a day at a time.
  func dayField(_ day: Binding<Date>, through last: Date = .distantFuture) -> some View {
    func moved(_ days: Int) -> (() -> Void)? {
      guard let date = Calendar.current.date(byAdding: .day, value: days, to: day.wrappedValue), date <= last else {
        return nil
      }
      return { day.wrappedValue = date }
    }
    return HStack(spacing: 6) {
      labelsHidden().datePickerStyle(.field).padding(.horizontal, 4).frame(height: 24).fieldEdge()
      // The arrow keys do the same in the field.
      Stepper("", onIncrement: moved(1), onDecrement: moved(-1)).labelsHidden().accessibilityHidden(true)
    }
  }
}

/// Has VoiceOver say what shows up away from where the reader is: an error, or what a form still needs.
@MainActor func announce(_ text: String?) {
  if let text, !text.isEmpty { AccessibilityNotification.Announcement(text).post() }
}

/// Something a form shows but doesn't change.
struct FormFact: View {
  let name: String
  let value: String
  var about: String?

  init(_ name: String, _ value: String, about: String? = nil) {
    self.name = name
    self.value = value
    self.about = about
  }

  var body: some View {
    FormRow(name, about: about) {
      Text(verbatim: value).textSelection(.enabled).accessibilityLabel("\(name), \(value)")
    }
  }
}

/// A number, on the right in a field as wide as every other one. `context` goes before it on the same line.
struct FormNumber<Field: Hashable, Context: View>: View {
  let name: String
  @Binding var text: String
  let focus: FocusState<Field?>.Binding
  let field: Field
  let prompt: String
  let about: String?
  let note: FormNote?
  private let context: Context

  init(
    _ name: String, text: Binding<String>, focus: FocusState<Field?>.Binding, field: Field, prompt: String = "",
    about: String? = nil, problem: String? = nil, note: FormNote? = nil, @ViewBuilder context: () -> Context
  ) {
    self.name = name
    _text = text
    self.focus = focus
    self.field = field
    self.prompt = prompt
    self.about = about
    self.note = .number(text.wrappedValue, problem: problem, else: note)
    self.context = context()
  }

  init(
    _ name: String, text: Binding<String>, focus: FocusState<Field?>.Binding, field: Field, prompt: String = "",
    about: String? = nil, problem: String? = nil, note: FormNote? = nil
  ) where Context == EmptyView {
    self.init(
      name, text: text, focus: focus, field: field, prompt: prompt, about: about, problem: problem, note: note
    ) { EmptyView() }
  }

  var body: some View {
    FormRow(name, about: about, note: note) {
      HStack(alignment: .firstTextBaseline, spacing: 8) { context }.font(Studio.detail)
      Spacer(minLength: 0)
      FormText(name, text: $text, prompt: prompt)
        .multilineTextAlignment(.trailing).monospacedDigit().frame(width: 130).focused(focus, equals: field)
    }
  }
}

/// What Save records, ruled off under the figures it comes from: in words, and what it comes to.
struct FormTotal: View {
  let summary: FormSummary?

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 20) {
      if let summary {
        LedgerLabel(summary.text, detail: summary.place)
        Spacer(minLength: 0)
        // An entry that only moves or splits shares comes to nothing.
        if let total = summary.total {
          Text(verbatim: total).fontWeight(.semibold).monospacedDigit().fixedSize()
        }
      } else {
        Text("Total").foregroundStyle(Studio.muted)
        Spacer(minLength: 0)
        Text(verbatim: "—").foregroundStyle(Studio.muted).accessibilityLabel("Not complete yet")
      }
    }
    .textSelection(.enabled)
    // As high as the two lines it gets, so that the buttons stay where they are.
    .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
    .padding(.top, 9).padding(.bottom, 8)
    .overlay(alignment: .top) { Hairline(color: Studio.rule) }
    .overlay(alignment: .bottom) {
      VStack(spacing: 3) {
        Hairline(color: Studio.rule)
        Hairline(color: Studio.rule)
      }
    }
    .accessibilityElement(children: .combine)
  }
}

/// A sentence between the fields and the buttons.
struct FormMessage: View {
  let text: String
  let tint: Color

  init(_ text: String, tint: Color = Studio.muted) {
    self.text = text
    self.tint = tint
  }

  var body: some View {
    Text(verbatim: text).font(Studio.detail).foregroundStyle(tint).textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
  }
}

/// Cancel, and the one thing the form does, on the right. Anything else it offers is on the left.
struct FormButtons<Others: View>: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject var model: StatusModel
  let action: String
  /// False while Return belongs to something else, such as a suggestion chosen with the arrow keys.
  let returns: Bool
  /// A save whose outcome isn't known can be tried again, not left.
  let pending: Bool
  let enabled: Bool
  private let save: () -> Void
  private let others: Others

  init(
    _ action: String, model: StatusModel, returns: Bool = true, pending: Bool = false, enabled: Bool = true,
    save: @escaping () -> Void, @ViewBuilder others: () -> Others
  ) {
    self.action = action
    self.model = model
    self.returns = returns
    self.pending = pending
    self.enabled = enabled
    self.save = save
    self.others = others()
  }

  init(
    _ action: String, model: StatusModel, returns: Bool = true, pending: Bool = false, enabled: Bool = true,
    save: @escaping () -> Void
  ) where Others == EmptyView {
    self.init(action, model: model, returns: returns, pending: pending, enabled: enabled, save: save) { EmptyView() }
  }

  var body: some View {
    HStack(spacing: 8) {
      others
      Spacer(minLength: 0)
      if model.saving { ProgressView().controlSize(.small) }
      Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(model.saving || pending)
      Button(action, action: save).prominentButton().keyboardShortcut(returns ? .defaultAction : nil)
        .disabled(!model.canEdit || !enabled)
    }
  }
}

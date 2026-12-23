import SwiftUI

final class AccountsDraft: ObservableObject {
  @Published var selection: Int?
}

private enum AccountsColumn { case account, tracking, share, value, edit }

struct AccountsWorkspace: View {
  @Environment(\.detailWidth) private var width
  let payload: DesktopPayload
  @ObservedObject var draft: AccountsDraft
  let add: () -> Void
  let edit: (DesktopAccount) -> Void
  let setRoom: (String) -> Void
  let showArchived: () -> Void
  /// Room types worth showing: ones with room entered, or an account that uses them. With
  /// neither, all of them, so room can be entered before the account is opened.
  private var roomTypes: [String] {
    let used = ContributionRoom.types.filter { type in
      payload.room.contains { $0.accountType == type } || payload.accounts.contains { $0.type == type }
    }
    return used.isEmpty ? ContributionRoom.types : used
  }

  private var columns: LedgerColumns<AccountsColumn> {
    LedgerColumns(
      [
        .text(.account, String(localized: "Account")),
        .text(.tracking, String(localized: "Tracked"), from: 760),
        .figure(.share, String(localized: "Share"), width: 64),
        .figure(.value, String(localized: "Value"), width: 120),
        .figure(.edit, "", width: 64),
      ], in: width - 2 * Studio.margin)
  }

  var body: some View {
    let privacy = payload.status.privacy
    LedgerPage {
      VStack(alignment: .leading, spacing: 16) {
        HStack {
          if let archived = payload.archivedAccounts?.count, archived > 0 {
            Button(
              archived == 1 ? String(localized: "1 archived") : String(localized: "\(archived) archived"),
              action: showArchived
            )
            .linkButton().help("Archived accounts are listed in Settings › Data, to unarchive them")
          }
          Spacer()
          Button("Add account", systemImage: "plus", action: add).needsEditing()
        }
        accounts(privacy: privacy)
      }
      LedgerSection(String(localized: "Contribution room")) {
        ForEach(roomTypes, id: \.self) { type in
          let room = payload.room.first { $0.accountType == type }
          roomRow(type, room, privacy: privacy) {
            Button(room == nil ? String(localized: "Set…") : String(localized: "Update…")) { setRoom(type) }
              .needsEditing().controlSize(.small)
              .accessibilityLabel(
                room == nil
                  ? String(localized: "Set \(DesktopAccount.typeLabel(type)) room")
                  : String(localized: "Update \(DesktopAccount.typeLabel(type)) room"))
          }
        }
        // Room entered in the terminal for other types (e.g. RESP) is shown, not edited here.
        ForEach(payload.room.filter { !ContributionRoom.types.contains($0.accountType) }) { r in
          roomRow(r.accountType, r, privacy: privacy) { EmptyView() }
        }
        LedgerNote(
          String(
            localized:
              "Deposits to your accounts of each type are subtracted. Confirm the figures against CRA My Account before contributing."
          ))
      } trailing: {
        Text("In CAD, from the room you entered")
      }
    }
  }

  private func accounts(privacy: Bool) -> some View {
    let columns = self.columns
    let base = payload.status.base
    return LedgerSection(String(localized: "Accounts"), columns: columns) {
      ForEach(payload.accounts) { a in
        let row = payload.status.accounts.first { $0.name == a.name }
        LedgerRow(columns, combined: false) { column in
          switch column {
          case .account:
            LedgerCell(
              a.name,
              detail: [
                DesktopAccount.typeLabel(a.type), a.institution, columns.contains(.tracking) ? "" : tracking(a),
              ].filter { !$0.isEmpty }.joined(separator: " · "), detailLines: columns.contains(.tracking) ? 1 : 2)
          case .tracking: LedgerCell(tracking(a), tint: Studio.muted)
          case .share: LedgerCell(netWorthShare(row).map { privacy ? Format.mask : $0 } ?? "—")
          case .value: LedgerCell(Format.money(row?.value ?? 0, base, privacy: privacy))
          case .edit:
            Button("Edit…") { edit(a) }.needsEditing().controlSize(.small).accessibilityLabel("Edit \(a.name)")
          }
        }
        .contentShape(Rectangle())
        .modifier(AccountMenu { edit(a) })
      }
      if !payload.accounts.isEmpty {
        LedgerTotalRow(columns) { column in
          switch column {
          case .account: LedgerCell(String(localized: "Net worth"))
          case .value: LedgerCell(Format.money(payload.status.netWorth, base, privacy: privacy))
          case .tracking, .share, .edit: EmptyView()
          }
        }
      }
    }
  }

  private func tracking(_ a: DesktopAccount) -> String {
    a.trackCash
      ? String(localized: "Holdings and cash, in \(a.currency)") : String(localized: "Holdings only, in \(a.currency)")
  }

  private func roomRow(
    _ type: String, _ room: ContributionRoom?, privacy: Bool, @ViewBuilder action: () -> some View
  ) -> some View {
    LedgerLine {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 12) {
          LedgerLabel(
            DesktopAccount.typeLabel(type),
            detail: room.map {
              let start = Format.money($0.startingRoom, "CAD", privacy: privacy)
              return String(localized: "From \(start) on January 1, \(String($0.asOfYear))")
            } ?? String(localized: "Not set yet"))
          Spacer(minLength: 0)
          if let room { RoomRemaining(room: room, privacy: privacy) }
          action()
        }
        // Proportions reveal what amounts hide, so privacy mode hides the bar too.
        if !privacy, let room, let usage = AccountsRoomUsage(room) {
          AccountsRoomBar(usage: usage, type: type)
        }
      }
    }
  }

  /// The account's share of net worth ("23.4%"), when there's more than one account to share a
  /// positive net worth and every share lies between 0 and 100%. An account in debt (overdrawn
  /// cash) has a negative share and pushes the others' past the whole, which reads as nonsense, so
  /// then no row shows one. The tolerance absorbs rounding left in a cash balance.
  private func netWorthShare(_ row: AccountRow?) -> String? {
    guard let row, payload.accounts.count > 1, (payload.status.netWorth ?? 0) > 0,
      payload.status.accounts.allSatisfy({ (-0.05...100.05).contains($0.weight) })
    else { return nil }
    return shownPercent(row.weight)
  }
}

/// Reads `canEdit` itself: a menu takes what's disabled in it from the view it's attached to.
private struct AccountMenu: ViewModifier {
  @Environment(\.canEdit) private var canEdit
  let edit: () -> Void

  init(edit: @escaping () -> Void) { self.edit = edit }

  func body(content: Content) -> some View {
    content.contextMenu { Button("Edit Account…", action: edit).disabled(!canEdit) }
  }
}

/// Room used against the room there was to use, both since January 1 of the year the room was
/// entered for, from the engine's own figures. The engine works out
/// `remaining = startingRoom + newLimits + withdrawalsAddedBack − contributions − forfeited`, so the
/// room available is `remaining + contributions`. nil when a figure is missing (no exchange rate
/// or transfer price, or an older engine), or when there was nothing to use and nothing used.
private struct AccountsRoomUsage {
  let used: Double
  let available: Double
  let remaining: Double

  init?(_ room: ContributionRoom) {
    guard let remaining = room.remaining, let used = room.contributions else { return nil }
    self.used = used
    self.remaining = remaining
    available = remaining + used
    guard over || available > 0 else { return nil }
  }

  /// More contributed than the room allows: CRA charges 1% a month on the excess.
  var over: Bool { remaining < 0 }
  var fraction: Double { over ? 1 : min(max(used / available, 0), 1) }
}

/// A slim bar of room used, and the figures in words beside it.
private struct AccountsRoomBar: View {
  let usage: AccountsRoomUsage
  let type: String

  private var caption: String {
    func money(_ value: Double) -> String { Format.money(value, "CAD", privacy: false) }
    if usage.over { return String(localized: "Over-contributed by \(money(-usage.remaining))") }
    return String(localized: "\(money(usage.used)) of \(money(usage.available)) used")
  }

  var body: some View {
    HStack(spacing: 12) {
      GeometryReader { geo in
        ZStack(alignment: .leading) {
          Capsule().fill(Studio.raised)
          Capsule().fill(usage.over ? Studio.caution : Studio.muted).frame(width: geo.size.width * usage.fraction)
        }
      }.frame(height: 4)
      Text(caption).font(Studio.detail).monospacedDigit()
        .foregroundStyle(usage.over ? Studio.caution : Studio.muted)
        .lineLimit(1).layoutPriority(1)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(String(localized: "\(DesktopAccount.typeLabel(type)) room used"))
    .accessibilityValue(caption)
  }
}

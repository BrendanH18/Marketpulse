import SwiftUI

struct AccountsWorkspace: View {
  let payload: DesktopPayload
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
  /// Two cards side by side once each can have 440 points; one account keeps the full width.
  private var cardColumns: [GridItem] {
    payload.accounts.count > 1
      ? [GridItem(.adaptive(minimum: 440), spacing: 18, alignment: .top)]
      : [GridItem(.flexible(), alignment: .top)]
  }
  var body: some View {
    let privacy = payload.status.privacy
    ScrollView {
      VStack(spacing: 18) {
        HStack {
          Text("\(payload.accounts.count) active accounts").foregroundStyle(Studio.muted)
          if let archived = payload.archivedAccounts?.count, archived > 0 {
            Button(
              archived == 1 ? String(localized: "1 archived") : String(localized: "\(archived) archived"),
              action: showArchived
            )
            .buttonStyle(.link).help("Archived accounts are listed in Settings › Data, to unarchive them")
          }
          Spacer()
          Button("Add account", systemImage: "plus", action: add).needsEditing()
        }
        LazyVGrid(columns: cardColumns, spacing: 18) {
          ForEach(payload.accounts) { a in
            accountCard(a, privacy: privacy)
          }
        }
        Surface(
          String(localized: "Contribution room"), trailing: String(localized: "IN CAD · FROM THE ROOM YOU ENTERED")
        ) {
          ForEach(roomTypes, id: \.self) { type in
            let room = payload.room.first { $0.accountType == type }
            VStack(alignment: .leading, spacing: 8) {
              HStack {
                VStack(alignment: .leading, spacing: 4) {
                  Text(DesktopAccount.typeLabel(type))
                  Text(
                    room.map {
                      let start = Format.money($0.startingRoom, "CAD", privacy: privacy)
                      return String(localized: "From \(start) on January 1, \(String($0.asOfYear))")
                    } ?? String(localized: "Not set yet")
                  ).font(.system(size: 11)).foregroundStyle(Studio.muted)
                }
                Spacer()
                if let room {
                  RoomRemaining(room: room, privacy: privacy)
                }
                Button(room == nil ? String(localized: "Set…") : String(localized: "Update…")) { setRoom(type) }
                  .needsEditing().controlSize(.small)
                  .accessibilityLabel(
                    room == nil
                      ? String(localized: "Set \(DesktopAccount.typeLabel(type)) room")
                      : String(localized: "Update \(DesktopAccount.typeLabel(type)) room"))
              }
              // Proportions reveal what amounts hide, so privacy mode hides the bar too.
              if !privacy, let room, let usage = AccountsRoomUsage(room) {
                AccountsRoomBar(usage: usage, type: type)
              }
            }
          }
          // Room entered in the terminal for other types (e.g. RESP) is shown, not edited here.
          ForEach(payload.room.filter { !ContributionRoom.types.contains($0.accountType) }) { r in
            VStack(alignment: .leading, spacing: 8) {
              HStack {
                Text(DesktopAccount.typeLabel(r.accountType))
                Spacer()
                RoomRemaining(room: r, privacy: privacy)
              }
              if !privacy, let usage = AccountsRoomUsage(r) {
                AccountsRoomBar(usage: usage, type: r.accountType)
              }
            }
          }
          Text(
            "Deposits to your accounts of each type are subtracted. Confirm the figures against CRA My Account before contributing."
          ).font(.system(size: 11)).foregroundStyle(Studio.muted)
        }
      }.padding(.horizontal, 30).padding(.bottom, 24)
    }
  }

  private func accountCard(_ a: DesktopAccount, privacy: Bool) -> some View {
    let row = payload.status.accounts.first { $0.name == a.name }
    return Surface(a.name, trailing: DesktopAccount.typeLabel(a.type)) {
      HStack(spacing: 16) {
        VStack(alignment: .leading, spacing: 8) {
          Text(a.institution.isEmpty ? String(localized: "Personal account") : a.institution).foregroundStyle(
            Studio.muted)
          Text(
            a.trackCash
              ? String(localized: "Holdings and cash are tracked · \(a.currency)")
              : String(localized: "Holdings are tracked; cash is excluded · \(a.currency)")
          ).font(.system(size: 11)).foregroundStyle(Studio.muted).fixedSize(horizontal: false, vertical: true)
          Button("Edit account…") { edit(a) }.needsEditing().controlSize(.small)
            .accessibilityLabel("Edit \(a.name)")
        }
        Spacer(minLength: 0)
        VStack(alignment: .trailing, spacing: 4) {
          Text(Format.money(row?.value ?? 0, payload.status.base, privacy: privacy))
            .font(.system(size: 24, weight: .medium)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.6)
          if let share = netWorthShare(row) {
            Text("\(privacy ? Format.mask : share) of net worth").font(.system(size: 11)).monospacedDigit()
              .foregroundStyle(Studio.muted)
          }
        }.layoutPriority(1)
      }
    }.modifier(AccountMenu { edit(a) })
  }

  /// The account's share of net worth ("23.4%"), when there's more than one account to share a
  /// positive net worth and every share lies between 0 and 100%. An account in debt (overdrawn
  /// cash) has a negative share and pushes the others' past the whole, which reads as nonsense, so
  /// then no card shows one. The tolerance absorbs rounding left in a cash balance.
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
    let tint = usage.over ? Studio.warn : Studio.mint
    HStack(spacing: 10) {
      GeometryReader { geo in
        ZStack(alignment: .leading) {
          Capsule().fill(Studio.muted.opacity(0.18))
          Capsule().fill(tint).frame(width: geo.size.width * usage.fraction)
        }
      }.frame(height: 6)
      Text(caption).font(.system(size: 11)).monospacedDigit().foregroundStyle(usage.over ? Studio.warn : Studio.muted)
        .lineLimit(1).layoutPriority(1)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(String(localized: "\(DesktopAccount.typeLabel(type)) room used"))
    .accessibilityValue(caption)
  }
}

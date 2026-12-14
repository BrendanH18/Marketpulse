import SwiftUI

struct AccountsWorkspace: View {
  let payload: DesktopPayload
  let canEdit: Bool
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
          Button("Add account", systemImage: "plus", action: add).disabled(!canEdit)
        }
        ForEach(payload.accounts) { a in
          Surface(a.name, trailing: DesktopAccount.typeLabel(a.type)) {
            HStack {
              VStack(alignment: .leading, spacing: 8) {
                Text(a.institution.isEmpty ? String(localized: "Personal account") : a.institution).foregroundStyle(
                  Studio.muted)
                Text(
                  a.trackCash
                    ? String(localized: "Holdings and cash are tracked · \(a.currency)")
                    : String(localized: "Holdings are tracked; cash is excluded · \(a.currency)")
                ).font(.system(size: 11)).foregroundStyle(Studio.muted)
                Button("Edit account…") { edit(a) }.disabled(!canEdit).controlSize(.small)
                  .accessibilityLabel("Edit \(a.name)")
              }
              Spacer()
              Text(
                Format.money(
                  payload.status.accounts.first { $0.name == a.name }?.value ?? 0,
                  payload.status.base, privacy: privacy)
              )
              .font(.system(size: 24, weight: .medium)).monospacedDigit()
            }
          }.contextMenu {
            Button("Edit Account…") { edit(a) }.disabled(!canEdit)
          }
        }
        Surface(
          String(localized: "Contribution room"), trailing: String(localized: "IN CAD · FROM THE ROOM YOU ENTERED")
        ) {
          ForEach(roomTypes, id: \.self) { type in
            let room = payload.room.first { $0.accountType == type }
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
                .disabled(!canEdit).controlSize(.small)
                .accessibilityLabel(
                  room == nil
                    ? String(localized: "Set \(DesktopAccount.typeLabel(type)) room")
                    : String(localized: "Update \(DesktopAccount.typeLabel(type)) room"))
            }
          }
          // Room entered in the terminal for other types (e.g. RESP) is shown, not edited here.
          ForEach(payload.room.filter { !ContributionRoom.types.contains($0.accountType) }) { r in
            HStack {
              Text(DesktopAccount.typeLabel(r.accountType))
              Spacer()
              RoomRemaining(room: r, privacy: privacy)
            }
          }
          Text(
            "Deposits to your accounts of each type are subtracted. Confirm the figures against CRA My Account before contributing."
          ).font(.system(size: 11)).foregroundStyle(Studio.muted)
        }
      }.padding(.horizontal, 30).padding(.bottom, 24)
    }
  }
}

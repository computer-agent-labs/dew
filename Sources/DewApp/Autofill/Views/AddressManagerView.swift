import AppKit
import DewCore
import SwiftUI

/// Settings › Passwords & AutoFill under its password-manager picker: a tab strip (Passwords, Addresses, Cards) over the
/// saved passwords (`PasswordManagerView`, locked until Touch ID), the saved addresses (`AddressManagerView`, no lock) or
/// the saved cards (`CardManagerView`, locked until Touch ID). It
/// opens on `env.autofillSection` ("Show saved addresses" and the suggestions' "Manage addresses…" set it).
struct AutofillManagerTabs: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: PasswordsSystem
  @State private var section: AutofillSection

  init(system: PasswordsSystem) {
    self.system = system
    _section = State(initialValue: system.autofill == nil ? .passwords : system.env.autofillSection)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let autofill = system.autofill {
        HStack(spacing: 4) {
          ForEach(AutofillSection.allCases, id: \.self) { tab in
            Button {
              section = tab
              system.env.autofillSection = tab
            } label: {
              Text(tab.title)
                .fontWeight(section == tab ? .semibold : .regular)
                .foregroundColor(section == tab ? .primary : .secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(theme.accent.opacity(section == tab ? 0.14 : 0))
                .smoothCornerRadius(7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.dewPlain)
            .accessibilityIdentifier("autofill.section.\(tab.rawValue)")
            .e2eFrame("autofill.section.\(tab.rawValue)")
          }
          Spacer(minLength: 0)
        }
        switch section {
        case .passwords: PasswordManagerView(system: system)
        case .addresses: AddressManagerView(system: autofill)
        case .cards: CardManagerView(system: autofill)
        }
      } else {
        PasswordManagerView(system: system)
      }
    }
  }
}

/// The saved addresses: a searchable list ("Saved addresses") and a detail card, built like the passwords' — Label,
/// Name, Company, Street, City, State / region, Postcode, Country, Phone, Email — with Edit / Save / Cancel and Delete
/// (→ "Delete permanently"), "+" for a new one.
struct AddressManagerView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: AutofillSystem

  @State private var searchText = ""
  @State private var selection: UUID?
  @State private var creating = false
  @State private var detailID = UUID()

  private var all: [SavedAddress] {
    _ = system.controller.revision
    return system.controller.allAddresses()
  }

  private var visible: [SavedAddress] {
    let terms = searchText.lowercased().split(separator: " ").map(String.init)
    guard !terms.isEmpty else { return all }
    return all.filter { address in
      let a = address.trimmed
      let keywords = [a.label, a.fullName, a.company, a.street, a.city, a.region, a.postcode, a.country, a.phone, a.email].joined(separator: " ").lowercased()
      return terms.allSatisfy(keywords.contains)
    }
  }

  var body: some View {
    VStack(spacing: 6) {
      HStack(spacing: 6) {
        PrefSearchField(placeholder: "Search addresses by name, street, city…", text: $searchText)
        Button {
          creating = true
          selection = nil
          detailID = UUID()
        } label: {
          Image(systemName: "plus").frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.standard(color: theme.background.highlighted(.low), foregroundColor: .secondary, horizontalPadding: 0, verticalPadding: 0,
                               fillContainer: true))
        .frame(width: 32, height: 32)
        .smoothCornerRadius(5)
        .dewToolTip("New address")
        .accessibilityIdentifier("autofill.addresses.new")
      }

      HStack(alignment: .top, spacing: 0) {
        ScrollView(showsIndicators: false) {
          LazyVStack(alignment: .leading, spacing: 3, pinnedViews: .sectionHeaders) {
            Section {
              if visible.isEmpty {
                Text(all.isEmpty ? "No saved addresses yet. Dew offers to save one when you fill in an address form." : "No matches")
                  .foregroundColor(.secondary)
                  .padding(10)
              }
              ForEach(Array(visible.enumerated()), id: \.element.id) { index, address in
                Button {
                  creating = false
                  selection = selection == address.id ? nil : address.id
                  detailID = UUID()
                } label: {
                  AddressRow(address: address, isSelected: selection == address.id && !creating)
                }
                .buttonStyle(.dewPlain)
                .e2eFrame("autofill.address.row.\(index)")
              }
            } header: {
              Text("Saved addresses")
                .font(.title3.weight(.semibold))
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.background.highlighted(.low).smoothCornerRadius(8))
                .padding(.top, 10)
            }
          }
          .frame(maxWidth: .infinity)
        }

        if creating || selection != nil {
          AddressDetailView(system: system, original: creating ? nil : all.first { $0.id == selection }) { saved in
            creating = false
            selection = saved?.id
            detailID = UUID()
          }
          .id(detailID)
          .e2eFrame("autofill.address.detail")
          .frame(width: 460)
          .padding(.leading, 10)
          .padding(.vertical, 10)
          .transition(.move(edge: .trailing).combined(with: .opacity))
        }
      }
      .padding(.horizontal, 10)
      .background(theme.background.highlighted(.low).opacity(0.5))
      .smoothCornerRadius(SettingsMetrics.cardRadius)
      .animationWrapper(.slowSmooth, value: selection == nil && !creating)
      .onChange(of: system.controller.revision) { _, _ in
        if let selected = selection, !all.contains(where: { $0.id == selected }) { selection = nil }
      }
    }
    .frame(minHeight: 300, maxHeight: .infinity)
  }
}

struct AddressRow: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let address: SavedAddress
  let isSelected: Bool
  @State private var hovered = false

  var body: some View {
    HStack(spacing: 10) {
      IconGlyph(icon: .symbol(address.label.lowercased() == "work" ? "building.2.fill" : "house.fill"), color: .secondary, size: 20)
        .frame(width: 20, height: 20)
      VStack(alignment: .leading, spacing: 0) {
        Text(address.title).font(.body.weight(.medium)).lineLimit(1)
        Text(address.summary).font(.caption).foregroundColor(.secondary).lineLimit(1)
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(theme.accent.opacity((isSelected ? 1 : hovered ? 0.6 : 0) * 0.4))
    .contentShape(Rectangle())
    .smoothCornerRadius(6)
    .cmdHover { hovered = $0 }
  }
}

/// One address's card (the passwords' `CredentialDetailView` layout): read-only until Edit; Save checks there's
/// something to save; Delete asks again ("Delete permanently").
struct AddressDetailView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: AutofillSystem
  let original: SavedAddress?
  let onSaved: (SavedAddress?) -> Void

  @State private var editing: Bool
  @State private var draft: SavedAddress
  @State private var status: String?
  @State private var deleteIntention = false

  init(system: AutofillSystem, original: SavedAddress?, onSaved: @escaping (SavedAddress?) -> Void) {
    self.system = system
    self.original = original
    self.onSaved = onSaved
    _editing = State(initialValue: original == nil)
    _draft = State(initialValue: original ?? SavedAddress())
  }

  private func save() {
    guard editing else { editing = true; return }
    let entry = draft.trimmed
    if let error = system.save(entry) {
      flash(error)
      return
    }
    editing = false
    onSaved(entry)
  }

  private func flash(_ text: String) {
    status = text
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(1.5))
      if status == text { status = nil }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        IconGlyph(icon: .symbol("house.fill"), color: theme.accent, font: .system(size: 20), size: 30)
          .frame(width: 30, height: 30)
        Text(draft.isEmpty && draft.label.isEmpty ? "New address" : draft.title)
          .font(.headline)
          .lineLimit(1)
      }
      .frame(height: 32)
      .padding(.bottom, 4)

      ScrollView(showsIndicators: false) {
        VStack(alignment: .leading, spacing: 6) {
          field("Label", icon: "tag.fill", placeholder: "label (optional): Home, Work", \.label)
          field("Name", icon: "person.fill", placeholder: "full name", \.fullName)
          field("Company", icon: "building.2.fill", placeholder: "company", \.company)
          field("Street", icon: "signpost.right.fill", placeholder: "street address", \.street, lines: true)
          HStack(spacing: 6) {
            field("City", icon: "building.columns.fill", placeholder: "city", \.city)
            field("State / region", icon: draft.city.isEmpty && !editing ? "building.columns.fill" : nil, placeholder: "state / region", \.region)
          }
          HStack(spacing: 6) {
            field("Postcode", icon: "number", placeholder: "postcode", \.postcode)
            field("Country", icon: draft.postcode.isEmpty && !editing ? "globe" : nil, placeholder: "country", \.country)
          }
          field("Phone", icon: "phone.fill", placeholder: "phone", \.phone)
          field("Email", icon: "envelope.fill", placeholder: "email", \.email)
        }
      }

      if let status {
        Text(status).foregroundColor(.mildDanger)
      }

      VStack(alignment: .leading, spacing: 3) {
        Text("⚠️ Deleting an address can not be reverted.")
          .foregroundColor(.secondary.opacity(0.7))
          .font(.caption)
          .opacity(deleteIntention ? 1 : 0)

        HStack {
          if editing {
            if let original {
              Button(deleteIntention ? "Delete permanently" : "Delete") {
                if deleteIntention {
                  system.delete(original)
                  onSaved(nil)
                } else {
                  deleteIntention = true
                }
              }
              .buttonStyle(.simple(.mildDanger))
            }
            Spacer()
            Button("Cancel") {
              deleteIntention = false
              if let original {
                editing = false
                draft = original
              } else {
                onSaved(nil)
              }
            }
            .buttonStyle(.simple(Color.secondary))
          }
          Button(editing ? "Save" : "Edit", action: save)
            .buttonStyle(.simple(theme.accent))
            .accessibilityIdentifier("autofill.address.save")
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
      }
    }
    .padding(20)
    .background(theme.background)
    .panelOverlay(showShadow: true, showOverlay: true)
    .animationWrapper(.fastSnap, value: status)
    .animationWrapper(.fastSnap, value: editing)
  }

  /// A field's row: editable after Edit; read-only before, and left out while empty.
  @ViewBuilder
  private func field(_ title: String, icon: String?, placeholder: String, _ keyPath: WritableKeyPath<SavedAddress, String>, lines: Bool = false) -> some View {
    if editing || !draft[keyPath: keyPath].isEmpty {
      fieldRow(title, icon: icon, placeholder: placeholder, keyPath, lines: lines)
    }
  }

  private func fieldRow(_ title: String, icon: String?, placeholder: String, _ keyPath: WritableKeyPath<SavedAddress, String>, lines: Bool) -> some View {
    let text = Binding(get: { draft[keyPath: keyPath] }, set: { draft[keyPath: keyPath] = $0 })
    return HStack {
      if let icon {
        Image(systemName: icon)
          .foregroundColor(.secondary.opacity(0.7))
          .frame(width: 20)
          .dewToolTip(title, side: .leading)
      }
      HStack(spacing: 4) {
        Group {
          if editing {
            if lines {
              TextField(placeholder, text: text, axis: .vertical).lineLimit(1...3)
            } else {
              TextField(placeholder, text: text)
            }
          } else {
            Text(text.wrappedValue.isEmpty ? "—" : text.wrappedValue)
              .foregroundColor(text.wrappedValue.isEmpty ? .secondary.opacity(0.6) : .primary)
              .lineLimit(lines ? 3 : 1)
              .frame(maxWidth: .infinity, alignment: .leading)
              .textSelection(.enabled)
          }
        }
        .textFieldStyle(.plain)
        // The icon names the field; one without an icon says its name itself.
        .dewToolTip(icon == nil ? [DewToolTip(title)] : [], side: .leading)
        .accessibilityHint(Text(verbatim: title))
      }
      .passwordFieldChrome(theme)
    }
  }
}

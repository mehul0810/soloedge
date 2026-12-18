import LedgerCore
import UniformTypeIdentifiers
import SwiftUI

extension BusinessProfile {
    var invoiceDefaults: GSTDefaults {
        GSTDefaults(seller: seller, gstin: gstin, sac: sac, lut: lut, currency: currency, terms: terms, logo: logo)
    }
}

struct BusinessSettings: View {
    let pane: PreferencePane
    @Binding var draftCache: BusinessProfile?
    let profile: String
    let directory: URL
    @Binding var saved: BusinessProfile
    @State private var draft = BusinessProfile()
    @State private var feedback: String?
    @State private var unavailable = false
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 0) {
            StudioSheetHeader(title: pane.rawValue, subtitle: profile)
            Form {
                if pane == .business {
                    Section("Business details") {
                        HStack {
                            if let data = draft.logo, let picture = NSImage(data: data) {
                                Image(nsImage: picture).resizable().scaledToFit().frame(width: 64, height: 40).accessibilityLabel("Invoice logo")
                                Button("Remove Logo") { draft.logo = nil }.buttonStyle(.studioDestructive)
                            }
                            Button("Choose Logo…") {
                                let panel = NSOpenPanel()
                                panel.allowedContentTypes = [.png, .jpeg]
                                if panel.runModal() == .OK, let url = panel.url {
                                    do {
                                        let file = try FileHandle(forReadingFrom: url)
                                        defer { try? file.close() }
                                        draft.logo = try InvoiceLogo.thumbnail(file.read(upToCount: 4 * 1024 * 1024 + 1) ?? Data())
                                        feedback = nil
                                    } catch { feedback = BusinessProfileError.logo.localizedDescription }
                                }
                            }.buttonStyle(.studioSecondary)
                        }
                        TextField("Legal business name", text: $draft.name)
                        TextField("Registered address", text: $draft.address, axis: .vertical).lineLimit(2...5)
                        Text("New invoices use these defaults. Existing invoices keep their original details.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                if pane == .invoices {
                    Section("Invoicing") {
                        TextField("Invoice series", text: $draft.series)
                        TextField("Currency", text: $draft.currency)
                        TextField("Payment terms", text: $draft.terms, axis: .vertical).lineLimit(1...4)
                    }
                }
                if pane == .taxes {
                    Section("Indian tax registration") {
                        TextField("GSTIN", text: $draft.gstin)
                        TextField("PAN", text: $draft.pan)
                        TextField("Default service code (SAC)", text: $draft.sac)
                        TextField("LUT reference", text: $draft.lut)
                        Text("Optional. The first two digits of the GSTIN identify the supplier’s state or territory. Verify tax treatment on each invoice.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .studioForm()
            VStack(alignment: .leading, spacing: 10) {
                if let feedback { Text(feedback).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    Text(draft == saved ? "Stored locally in this profile and included in encrypted backups." : "Save applies changes across Business profile, Invoicing and Taxes.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Revert") { draft = saved; feedback = nil }.buttonStyle(.studioSecondary).disabled(draft == saved)
                    Button("Save Changes") {
                        do {
                            saved = try draft.save(in: directory, replacing: saved)
                            draft = saved
                            draftCache = nil
                            feedback = "Business settings saved."
                        } catch { feedback = error.localizedDescription }
                    }.buttonStyle(.studioPrimary).keyboardShortcut(.defaultAction).disabled(draft == saved || unavailable)
                }
            }
            .studioFooter()
        }
        .studioSurface()
        .onChange(of: draft) { if loaded { draftCache = draft == saved ? nil : draft; if draft != saved { feedback = nil } } }
        .onChange(of: pane) { feedback = nil }
        .onAppear {
            guard !loaded else { return }
            do {
                saved = try BusinessProfile.load(in: directory)
                draft = draftCache ?? saved
                loaded = true
                unavailable = false
            } catch {
                unavailable = true
                feedback = BusinessProfileError.invalid.localizedDescription
            }
        }
    }
}

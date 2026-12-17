import AppKit
import LedgerCore
import SwiftUI

struct ProfileHome: View {
    let testing: Bool
    let open: (LocalProfiles.Profile, LedgerLaunchLocation) -> Void
    @State private var library: LocalProfiles?
    @State private var profiles: [LocalProfiles.Profile] = []
    @State private var creating = false
    @State private var root: URL?
    @State private var restoring = false
    @State private var name = ""
    @State private var error: String?
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 9) {
                StudioLogo()
                Text("SoloEdge").font(.system(size: 22, weight: .bold)).tracking(-0.8)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(creating ? "Create a local profile" : "Open a profile")
                    .font(.system(size: 32, weight: .bold)).tracking(-0.8).accessibilityAddTraits(.isHeader)
                Text(testing ? "Temporary test folder. Your regular profiles are unavailable." :
                     "Each profile keeps its own records on this Mac.")
                    .font(.system(size: 15)).foregroundStyle(.secondary)
            }
            if library == nil {
                if error == nil { ProgressView() } else { Button("Try Again", action: reload).buttonStyle(.studioSecondary) }
            } else if creating {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Profile name").font(.headline)
                    TextField("Your name or business", text: $name)
                        .accessibilityLabel("Profile name").focused($editing)
                        .textFieldStyle(.roundedBorder).controlSize(.large).task { await Task.yield(); editing = true }
                        .onChange(of: name) { error = nil }
                    Text("Use up to 50 characters. The name is visible in Finder to anyone using this Mac account.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if !profiles.isEmpty {
                        Button("Cancel") { creating = false; error = nil; name = "" }.buttonStyle(.studioSecondary)
                            .keyboardShortcut(.cancelAction)
                    }
                    Spacer()
                    Button("Create Profile") { create() }
                        .keyboardShortcut(.defaultAction).buttonStyle(.studioPrimary)
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.controlSize(.large)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(profiles, id: \.self) { profile in
                            Button { select(profile) } label: {
                                HStack {
                                    Text(profile.title).font(.system(size: 15, weight: .semibold))
                                        .lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text("Open").foregroundStyle(Color.accentColor).fontWeight(.medium)
                                }
                                .padding(.horizontal, 14).frame(height: 46).contentShape(Rectangle())
                            }
                            .buttonStyle(.studioRow).help("Open " + profile.title)
                            .accessibilityLabel("Open " + profile.title)
                            if profile != profiles.last { Divider().padding(.horizontal, 14) }
                        }
                    }.padding(4)
                }
                .frame(minHeight: 55, maxHeight: min(196, CGFloat(profiles.count * 47 + 8)))
                .background(.background, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.1)))
                Button("New Profile…") { name = ""; error = nil; creating = true }
                    .buttonStyle(.studioPrimary)
            }
            if root != nil, library != nil {
                Button("Restore Encrypted Backup…") { restoring = true }.buttonStyle(.studioLink)
            }
            if let error {
                Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: 430).padding(24)
        .frame(minWidth: 650, maxWidth: .infinity, minHeight: 520, maxHeight: .infinity)
        .studioSurface()
        .onAppear(perform: reload)
        .sheet(isPresented: $restoring) {
            if let root { VaultRestore(root: root, temporary: testing, finished: reload) }
        }
    }

    private func reload() {
        error = nil
        do {
            let location = try LedgerLaunchLocation.prepare(arguments: Array(CommandLine.arguments.dropFirst())) {
                try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                            appropriateFor: nil, create: true)
            }
            root = location.fileURL.deletingLastPathComponent()
            let source = LocalProfiles(location: location)
            profiles = try source.profiles()
            library = source
            creating = profiles.isEmpty
        } catch {
            self.error = "Couldn’t access the profile folder. Check folder permissions and launch options, then try again."
        }
    }

    private func select(_ profile: LocalProfiles.Profile) {
        guard let library else { return }
        do { open(profile, try library.location(for: profile)) }
        catch { self.error = "Couldn’t open this profile. Check its folder and file permissions." }
    }

    private func create() {
        guard let library else { return }
        do { select(try library.create(name)) }
        catch LocalProfileError.invalidName {
            error = "Use letters or numbers and simple punctuation. Avoid slashes, leading or trailing dots, and “Existing ledger”."
        } catch LocalProfileError.duplicateName {
            error = "That name is already in use. Choose a different name."
        } catch {
            self.error = "Couldn’t create the profile. Check available storage and folder permissions."
        }
    }
}

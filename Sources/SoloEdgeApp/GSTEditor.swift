import LedgerCore
import SwiftUI

struct GSTDefaults {
    var seller = ""
    var gstin = ""
    var sac = ""
    var lut = ""
    var currency = "INR"
    var terms = ""
    var logo: Data?
}

struct GSTEditor: View {
    @Binding var gst: GST
    var body: some View {
        Picker("Supply", selection: $gst.mode) {
            ForEach(GST.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        TextField("Supplier GSTIN", text: $gst.supplier).monospacedDigit()
        TextField("Service code (SAC)", text: $gst.sac).monospacedDigit()
        if gst.isExport {
            TextField("Destination country", text: $gst.place)
            if gst.mode == .lut { TextField("LUT reference", text: $gst.lut) }
        } else {
            TextField("Client GSTIN if registered", text: $gst.recipient)
            TextField("Place of supply · state name", text: $gst.place)
            TextField("Two-digit state code", text: $gst.placeCode)
        }
        if gst.hasRate { TextField("GST rate (%)", text: $gst.rate).monospacedDigit() }
        if gst.mode == .domestic && gst.placeCode.count == 2 {
            LabeledContent("Tax treatment") {
                Text(gst.treatment).font(.callout.weight(.semibold))
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Color.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        Text("Use one SAC and tax rate for all lines. Enter prices before tax. Verify the place of supply, eligibility and rate before issuing. No filing or IRN generation.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

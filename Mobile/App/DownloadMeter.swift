import SwiftUI

struct DownloadMeter: View {
    var bytes: Int64
    var total: Int64?
    var speed: Double
    var body: some View {
        if let total, total > 0 {
            ProgressView(value:Double(min(bytes,total)),total:Double(total))
        } else { ProgressView() }
        HStack {
            Text(String(format:"%.1f MB",Double(bytes)/1e6))
            if speed > 0 {
                Text(String(format:"%.2f MB/s",speed/1e6))
                if let total, total > bytes {
                    let seconds = Int(ceil(Double(total-bytes)/speed))
                    Text(String(format:"≈ %02d:%02d",seconds/60,seconds%60))
                }
            }
        }.font(.caption.monospacedDigit())
    }
}

import SwiftUI
import WidgetKit

@main
struct OpenLensActivityWidgetBundle: WidgetBundle {
    var body: some Widget {
        OpenLensLiveActivity()
        OpenLensSummaryLiveActivity()
    }
}

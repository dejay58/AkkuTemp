import WidgetKit
import SwiftUI

@main
struct AkkuTempWidgetBundle: WidgetBundle {
    var body: some Widget {
        TemperatureWidget()
        TempLiveActivity()
    }
}

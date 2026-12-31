import SwiftUI

struct CustomTabGroupPageView: View {
    let group: CustomTabGroup
    @ObservedObject var monitor: MonitorStore
    @ObservedObject var charge: ChargeViewModel
    @ObservedObject var layout: LayoutViewModel
    @ObservedObject var processVM: ProcessViewModel

    var body: some View {
        OverviewDashboardView(
            groupID: group.id,
            cards: group.cards,
            monitor: monitor,
            charge: charge,
            layout: layout,
            processVM: processVM
        )
    }
}

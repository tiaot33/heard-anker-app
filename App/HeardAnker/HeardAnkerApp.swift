// SPDX-License-Identifier: Apache-2.0

import SwiftUI

@main
struct HeardAnkerApp: App {
    @State private var engine = BeanSyncEngine()

    var body: some Scene {
        WindowGroup {
            RootView(engine: engine)
                .task {
                    engine.start()
                }
        }
    }
}

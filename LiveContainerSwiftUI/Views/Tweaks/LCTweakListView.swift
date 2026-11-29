//
//  LCTweakListView.swift
//  LiveContainerSwiftUI
//

import SwiftUI

struct LCTweakListView: View {
    var body: some View {
        NavigationView {
            LCTweakManagementRootView()
                .navigationViewStyle(StackNavigationViewStyle())
        }
    }
}

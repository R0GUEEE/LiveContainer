//
//  LCTweaksView.swift
//  LiveContainerSwiftUI
//

import SwiftUI

struct LCTweaksView: View {
    var body: some View {
        NavigationView {
            LCTweakManagementRootView()
                .navigationViewStyle(StackNavigationViewStyle())
        }
    }
}

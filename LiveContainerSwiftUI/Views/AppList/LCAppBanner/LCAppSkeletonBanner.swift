//
//  LCAppSkeletonBanner.swift
//  LiveContainerSwiftUI
//

import SwiftUI

struct LCAppSkeletonBanner: View {
    var body: some View {
        HStack {
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.gray.opacity(0.3))
                .frame(width: 60, height: 60)
            
            VStack(alignment: .leading, spacing: 5) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.gray.opacity(0.3))
                    .frame(width: 100, height: 16)
                
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.gray.opacity(0.3))
                    .frame(width: 150, height: 12)
                
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.gray.opacity(0.3))
                    .frame(width: 120, height: 8)
            }
            
            Spacer()
            
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.gray.opacity(0.3))
                .frame(width: 70, height: 32)
        }
        .padding()
        .frame(height: 88)
        .background(RoundedRectangle(cornerRadius: 22).fill(Color.gray.opacity(0.1)))
    }

}

/// The locked hidden-app placeholder in the denser
/// 显示模式 layouts, matching the real cell's shape
/// so unlocking doesn't shift the grid.
struct LCAppSkeletonCell: View {
    let layout: LCAppBannerLayout

    var body: some View {
        switch layout {
        case .banner:
            LCAppSkeletonBanner()
        case .card:
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.gray.opacity(0.3))
                    .frame(width: 46, height: 46)
                VStack(alignment: .leading, spacing: 5) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.gray.opacity(0.3))
                        .frame(width: 70, height: 14)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.gray.opacity(0.3))
                        .frame(width: 90, height: 10)
                }
                Spacer()
            }
            .padding(10)
            .frame(height: 72)
            .background(RoundedRectangle(cornerRadius: 18).fill(Color.gray.opacity(0.1)))
        case .grid:
            VStack(spacing: 5) {
                RoundedRectangle(cornerRadius: layout.iconSize * 0.22)
                    .fill(Color.gray.opacity(0.3))
                    .frame(width: layout.iconSize, height: layout.iconSize)
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.gray.opacity(0.3))
                    .frame(width: layout.iconSize * 0.8, height: 10)
            }
            .frame(height: layout.height)
        }
    }
}

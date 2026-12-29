import Photos
import SwiftUI
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientationLock: UIInterfaceOrientationMask = .portrait

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        AppDelegate.orientationLock
    }
}

@main
struct OfflineTubeApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var folderManager = FolderManager()
    @StateObject private var playerSettings = PlayerSettingsManager()

    init() {
        configureAppearance()
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(folderManager)
                .environmentObject(playerSettings)
                .preferredColorScheme(.dark)
        }
    }

    private func configureAppearance() {
        let bgColor = UIColor(red: 15.0 / 255.0, green: 15.0 / 255.0, blue: 15.0 / 255.0, alpha: 1.0)
        let separatorColor = UIColor(white: 1.0, alpha: 0.08)

        let tabAppearance = UITabBarAppearance()
        tabAppearance.configureWithOpaqueBackground()
        tabAppearance.backgroundColor = bgColor
        tabAppearance.shadowColor = separatorColor
        UITabBar.appearance().standardAppearance = tabAppearance
        UITabBar.appearance().scrollEdgeAppearance = tabAppearance

        let navAppearance = UINavigationBarAppearance()
        navAppearance.configureWithOpaqueBackground()
        navAppearance.backgroundColor = bgColor
        navAppearance.shadowColor = .clear
        navAppearance.titleTextAttributes = [.foregroundColor: UIColor.white]
        navAppearance.largeTitleTextAttributes = [.foregroundColor: UIColor.white]
        UINavigationBar.appearance().standardAppearance = navAppearance
        UINavigationBar.appearance().scrollEdgeAppearance = navAppearance
        UINavigationBar.appearance().compactAppearance = navAppearance
    }
}

private struct RootTabView: View {
    @EnvironmentObject private var folderManager: FolderManager
    @EnvironmentObject private var playerSettings: PlayerSettingsManager
    @Environment(\.scenePhase) private var scenePhase

    @State private var selectedTab: Int = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            FeedView()
                .tabItem {
                    Label("Главная", systemImage: "house.fill")
                }
                .tag(0)

            ChannelsView()
                .tabItem {
                    Label("Каналы", systemImage: "person.2.fill")
                }
                .tag(1)
        }
        .tint(.white)
        .background(OfflineTubeTheme.background.ignoresSafeArea())
        .task {
            await folderManager.autoSyncGalleryOnLaunch(
                autoLoadEnabled: playerSettings.autoLoadAllGalleryVideos
            )
        }
        .onChange(of: scenePhase) { newPhase in
            if newPhase == .active && playerSettings.autoLoadAllGalleryVideos {
                let currentAuth = PHPhotoLibrary.authorizationStatus(for: .readWrite)
                if currentAuth != folderManager.photoAuthorizationStatus {
                    Task {
                        await folderManager.refresh()
                    }
                }
            }
        }
    }
}

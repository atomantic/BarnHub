import SwiftUI
import SwiftData

@Observable
final class Router {
    var selectedTab: AppTab = .home
    var homePath = NavigationPath()
    var horsesPath = NavigationPath()
    var clientsPath = NavigationPath()
    var schedulePath = NavigationPath()
    var accountingPath = NavigationPath()

    /// The horse and client selected in the list beside the detail
    /// (`ListDetailSplit`), kept here so the sidebar and deep links can drive it.
    var selectedHorseID: PersistentIdentifier?
    var selectedClientID: PersistentIdentifier?
    /// Whether the Horses and Clients tabs show their list beside the detail.
    /// Set by the root view, which measures whichever tab is showing, so it's
    /// current even for a tab that isn't mounted (#160).
    var showsSplit = false

    /// Whether the list column's selection is what's on screen, so the sidebar
    /// should highlight it: not when a detail is pushed over the list.
    var showsHorseSelection: Bool { selectedTab == .horses && showsSplit && horsesPath.isEmpty }
    var showsClientSelection: Bool { selectedTab == .clients && showsSplit && clientsPath.isEmpty }

    /// Add/edit forms open as sheets instead of pushing (Mac, and iPad-sized
    /// windows). Set by the root view from the platform and size class.
    var presentsFormsAsSheets = false
    /// The form currently shown as a sheet, if any.
    var presentedForm: PresentedForm?
    /// Screens pushed inside the form sheet's own navigation stack, such as the
    /// paywall opened from a Pro lock in the form (#46). Cleared when a new form opens.
    var formPath = NavigationPath()

    struct PresentedForm: Identifiable {
        let id = UUID()
        let route: AnyHashable
    }

    /// Closes the form sheet only if it still shows the form `id`: a late close
    /// from an earlier form must leave a newer one open.
    func closeForm(id: PresentedForm.ID) {
        if presentedForm?.id == id { presentedForm = nil }
    }

    /// A root sheet that must be finished before anything else opens.
    enum BlockingSheet {
        case firstLaunch
    }

    /// What the root view's one sheet shows. Separate `.sheet` modifiers on the
    /// same view drop all but one presentation and leave its state set (#162).
    enum RootSheet: Identifiable {
        case blocking(BlockingSheet)
        case form(PresentedForm)

        var id: AnyHashable {
            switch self {
            case .blocking(let sheet): sheet
            case .form(let form): form.id
            }
        }
    }

    var blockingSheet: BlockingSheet?
    /// The welcome pages replayed from Settings, which presents them itself.
    var isReplayingWelcome = false

    var rootSheet: RootSheet? {
        get { blockingSheet.map(RootSheet.blocking) ?? presentedForm.map(RootSheet.form) }
        set {
            // SwiftUI only writes nil, to dismiss the sheet being shown.
            guard newValue == nil else { return }
            if blockingSheet != nil {
                blockingSheet = nil
            } else {
                presentedForm = nil
            }
        }
    }

    /// Whether onboarding or the storage bug report is up, so no form may open.
    var blocksForms: Bool {
        blockingSheet != nil || isReplayingWelcome
    }

    /// Menu navigation must not replace a form sheet that may contain edits.
    var blocksMenuNavigation: Bool {
        blocksForms || presentedForm != nil
    }

    func dismissForm() {
        presentedForm = nil
        formPath = NavigationPath()
    }

    enum AppTab: String, CaseIterable {
        case home, horses, clients, schedule, accounting

        var title: LocalizedStringKey {
            switch self {
            case .home:       "Home"
            case .horses:     "Horses"
            case .clients:    "Clients"
            case .schedule:   "Schedule"
            case .accounting: "Accounting"
            }
        }

        var icon: String {
            switch self {
            case .home: "house.fill"
            case .horses: "figure.equestrian.sports"
            case .clients: "person.2.fill"
            case .schedule: "calendar"
            case .accounting: "dollarsign.circle.fill"
            }
        }

        var keyboardShortcut: KeyEquivalent {
            switch self {
            case .home: "1"
            case .horses: "2"
            case .clients: "3"
            case .schedule: "4"
            case .accounting: "5"
            }
        }
    }

    /// The last route pushed and when, so a doubled tap on View Plans doesn't
    /// push the paywall twice (#65).
    @ObservationIgnored private var lastPush: (route: AnyHashable, at: Date)?
    /// How long a repeat of the paywall route is treated as a doubled tap.
    static let repeatPushInterval: TimeInterval = 0.5

    func navigate(to route: any Hashable, tab: AppTab? = nil, now: Date = .now) {
        if blocksForms, Self.isForm(route) { return }
        let key = AnyHashable(route)
        if key == AnyHashable(SubscriptionRoute.paywall), let lastPush, lastPush.route == key,
           now.timeIntervalSince(lastPush.at) < Self.repeatPushInterval {
            return
        }
        lastPush = (key, now)
        if let tab { selectedTab = tab }
        if presentsFormsAsSheets, Self.isForm(route) {
            formPath = NavigationPath()
            presentedForm = PresentedForm(route: AnyHashable(route))
            return
        }
        // A form sheet covers the tab, so a screen opened from inside it (View
        // Plans on a Pro lock) is pushed in the sheet, where the user can see it
        // and go Back to the form. Navigation that names a tab still goes there.
        if tab == nil, presentedForm != nil {
            formPath.append(route)
            return
        }
        switch selectedTab {
        case .home: homePath.append(route)
        case .horses: horsesPath.append(route)
        case .clients: clientsPath.append(route)
        case .schedule: schedulePath.append(route)
        case .accounting: accountingPath.append(route)
        }
    }

    /// Shows a horse's detail: selects it in the split when that's showing,
    /// otherwise pushes it onto the Horses stack.
    func showHorse(_ id: PersistentIdentifier) {
        selectedTab = .horses
        if showsSplit {
            popToRoot(tab: .horses)
            selectedHorseID = id
        } else {
            horsesPath.append(HorseRoute.detail(id))
        }
    }

    /// Shows a client's detail: selects it in the split when that's showing,
    /// otherwise pushes it onto the Clients stack.
    func showClient(_ id: PersistentIdentifier) {
        selectedTab = .clients
        if showsSplit {
            popToRoot(tab: .clients)
            selectedClientID = id
        } else {
            clientsPath.append(ClientRoute.detail(id))
        }
    }

    /// Add/edit screens: the routes that open as a sheet when `presentsFormsAsSheets`.
    static func isForm(_ route: any Hashable) -> Bool {
        switch route {
        case let r as HomeRoute: r.isForm
        case let r as HorseRoute: r.isForm
        case let r as ClientRoute: r.isForm
        case let r as AccountingRoute: r.isForm
        case let r as BarnRoute: r.isForm
        case let r as SubscriptionRoute: r.isForm
        default: false
        }
    }

    func switchTab(_ tab: AppTab) {
        selectedTab = tab
    }

    func popToRoot(tab: AppTab? = nil) {
        switch tab ?? selectedTab {
        case .home: homePath = NavigationPath()
        case .horses: horsesPath = NavigationPath()
        case .clients: clientsPath = NavigationPath()
        case .schedule: schedulePath = NavigationPath()
        case .accounting: accountingPath = NavigationPath()
        }
    }
}

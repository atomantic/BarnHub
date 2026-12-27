import Foundation

struct DeepLinkHandler {
    static func handle(url: URL, router: Router) {
        guard url.scheme == "barnhub" else { return }

        let host = url.host() ?? ""
        let pathComponents = url.pathComponents.filter { $0 != "/" }

        switch host {
        case "home":
            show(.home, router: router)

        case "horses":
            show(.horses, router: router)

        case "clients":
            show(.clients, router: router)

        case "accounting":
            show(.accounting, router: router)

        case "barn", "schedule":
            show(.schedule, router: router)

            if let first = pathComponents.first {
                switch first {
                case "supplies":
                    router.navigate(to: BarnRoute.supplies, tab: .schedule)
                case "reminders":
                    router.navigate(to: BarnRoute.reminders, tab: .schedule)
                case "notes":
                    router.navigate(to: BarnRoute.barnNotes, tab: .schedule)
                case "lessons":
                    router.navigate(to: BarnRoute.lessons, tab: .schedule)
                case "vet":
                    router.navigate(to: BarnRoute.vetSchedule, tab: .schedule)
                case "farrier":
                    router.navigate(to: BarnRoute.farrierSchedule, tab: .schedule)
                case "dentist":
                    router.navigate(to: BarnRoute.dentistSchedule, tab: .schedule)
                default:
                    break
                }
            }

        case "supplies":
            show(.home, router: router)
            router.navigate(to: HomeRoute.supplies, tab: .home)

        case "reports":
            show(.home, router: router)
            router.navigate(to: HomeRoute.reports, tab: .home)

        case "subscription":
            if pathComponents.first == "paywall" || pathComponents.isEmpty {
                show(.home, router: router)
                router.navigate(to: SubscriptionRoute.paywall, tab: .home)
            }

        default:
            BarnHubLogger.warning("Unhandled deep link host=\(host)")
        }
    }

    /// Goes to a tab's root for a recognized link. Closes any form sheet first,
    /// so the destination isn't hidden behind it.
    private static func show(_ tab: Router.AppTab, router: Router) {
        router.dismissForm()
        router.popToRoot(tab: tab)
        router.switchTab(tab)
    }
}

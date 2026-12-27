# Product ideas and competitive gaps

This file holds strategic notes, not the backlog. The backlog is the [GitHub issue tracker](https://github.com/atomantic/BarnHub/issues). When one of these ideas is prioritized, file an issue with a decided scope and remove it here. These notes moved from the retired `PLAN.md` on 2026-12-17.

## Competitive gaps

Verified against competitors' public feature and pricing pages on 2026-05-05. Each entry cites its source so it can be checked again as competitors change.

- **Multi-user / staff access (CloudKit shared zones).** Stable Secretary offers customizable staff, provider and owner permissions (stablesecretary.com/features). Barn Manager offers unlimited team users on its plans (barnmanager.com). BarnHub uses a single Apple ID today. This is a foundational gap for boarding barns with several staff using the system at once.
- **Boarder-facing client portal.** Stable Secretary ships Client Invoice & Booking Portals (stablesecretary.com/features). EquineGenie's clientGenie ($199 add-on) provides remote data entry (equinegenie.com). BarnHub has no logged-in client surface; PDFs are emailed.
- **Card payment processing.** Stable Secretary's Professional tier collects board payments through Stripe inside the app (stablesecretary.com/features). BarnHub records payments but doesn't process them. Any integration has to fit the "no third-party server" privacy model.
- **QuickBooks Online / Xero sync for invoices and transactions.** Barn Manager's Pro tier syncs invoices to QuickBooks Online (barnmanager.com). BarnHub exports CSV; a direct accounting integration would close the gap.
- **Show / competition tracking.** EquineGenie has show, race and event tracking (equinegenie.com). Barn Manager has competition scheduling (barnmanager.com). BarnHub has no shows feature; users approximate it with reminders and notes.
- **Breeding / foaling records.** EquineGenie's BREEDER tier ($449) is built around stallion books, mare cycles and foaling logs. Stable Secretary lists breeding records (equinegenie.com, stablesecretary.com/features). BarnHub has no breeding data model. This is niche, but valuable for breeding operations.
- **Structured training plans / skill progression.** EquineGenie's TRAINER tier ($399) covers training records (equinegenie.com). BarnHub tracks lessons (date, horse, client, notes) but not multi-stage training programs across many horses.

## Ideas

- Home screen widgets for at-a-glance barn stats
- iPad keyboard shortcuts and command menu
- Apple Watch companion for quick-log feeds and reminders
- Siri Shortcuts for common actions (log feed, mark reminder done)
- RTL layout pass if Arabic or Hebrew is added later
- Onboarding completion insight. Any measurement must stay on device to match the privacy promise; there is no analytics stack today.

# Changelog

## Unreleased

### Improvements

- The Resume Replacement and OK buttons shown after a restore or data deletion use the darker `barnGreenFill` green, so their white text meets WCAG AA contrast in Dark Mode (#301).

### Bug Fixes

- Deleting a horse or client now removes it right away from the linked client's Horses list or the linked horse's Clients list, instead of leaving a row that opened the deleted record (#303).
- Logging a weight or adding a document after the horse or client was deleted elsewhere now reports that the item was deleted, instead of confirming an entry that was never saved (#304).
- Importing a PDF from a cloud storage app whose file isn't downloaded yet now lets the app download it, instead of failing with "Could not open file" (#305).

## 1.8.0

### Documentation

- README now describes manual CI, local TestFlight deployment, supported Xcode targets, and the distinct test and screenshot simulator profiles (#145).
- README's screenshot section matches `take_screenshots.sh`: iPhone 17 Pro Max and iPad Pro 13-inch (M5) on the newest installed iOS runtime, with the `IPHONE_SIM`, `IPAD_SIM`, `SIM_OS` and opt-in iPhone Duo overrides (#271).

### Improvements

- Changing the currency in Settings now updates amounts across open screens and currency fields immediately, and shared preference keys and supported languages are centralized (#285).
- Shared app environment objects are injected consistently across main windows, macOS Settings, and root-presented sheets (#286).
- Navigation uses a shared route type for tab stacks, forms, and Pro checks. Home and Schedule open the same Supplies and Barn Notes destinations (#287).
- Send Feedback pre-fills the app version, build number, and device and operating system details in the email on macOS and when iOS Mail is unavailable (#282).
- Horse detail screens show assigned clients only to Pro users (#277).
- New feed plan entries use the selected product's default unit, including products created from the entry form (#275).
- Tap vet, farrier, and dentist entries in a horse's Health Timeline to edit them, or tap a weight entry to open the weight chart (#278).
- Log a horse’s weight directly from Weight Trend and see the new entry in the chart and history (#279).
- Photo imports and camera scans now use localized default document titles (#283).
- Reuse the shared tab navigation stacks in the iOS tab bar and format compact dates with the active calendar time zone (#288).
- Expense, negative balance, low-stock and overdue care amounts use a higher-contrast red that meets WCAG AA on cards in Light and Dark Mode. The Home finance metrics stack vertically at accessibility text sizes, and VoiceOver announces each document's type once instead of twice (#261).
- Health Timeline loads long histories in pages and updates when you save changes or iCloud imports new records (#113).
- Horse and client documents share the same import, preview, sharing, and deletion code (#153).
- Schedule responds faster when you pick another day in the same month or switch between Day, Week and Month: events are no longer reloaded and rebuilt each time (#185).
- Replacing your data from a backup needs less free storage and starts sooner: the backup is checked without writing a second temporary copy of its photos and documents. BarnHub still stops before deleting anything if there isn't room for the restored data (#188).
- `./scripts/test.sh` also runs the unit tests natively on macOS (the new `BarnHubMacTests` target), so the Mac PDF and file-sharing code is tested before release (#180).
- Home's horse, client and balance totals update right after a CSV import of horses, clients or transactions, including an import that stopped partway (#266).
- Home, Schedule and the vet, farrier and dentist lists no longer reread every care record after each save. Only the kind of record that changed is read again, in the background, so large imports, restores and everyday edits stutter less (#183).
- Reminders, Lessons and Barn Notes load only the records they are showing, so they stay quick as barn history grows (#186).
- Unit tests now cover loading, buying, restoring and revoking BarnHub Pro against the local StoreKit configuration, which gains the Lifetime product (#179).
- Home does less work as you use the app: horse and client counts and the All Time balance are recalculated only when those records change, the balance is computed in the background (so imports and restores stay responsive), and returning to Home on the same day no longer reloads its lists (#184).
- On Mac, Horse Detail shows medical notes and feeding in the right column, as on iPad, so the two columns are more even (#154).
- The Mac app download is about half the size: sample-data photos and the StoreKit test configuration no longer ship in release builds (#192).
- Tap a client's phone number, emergency number or email to call or write. Tap a transaction on a client to edit it or mark it paid. Payment History now shows the balance first, and an empty Horses section has a Manage Horses button (#196).
- The feed item form has a single Add or Save button in the toolbar, and the Feed Plan's removal confirmation uses the same toast as the rest of the app. Weight cards and history use the shared card style (#155).
- Reports loads only the transaction fields it shows, totals income, expenses and categories in one pass, and keeps monthly trend points stable while the chart redraws (#187).
- Filled green buttons and the PRO badge use a darker green (`barnGreenFill`) so their white text meets WCAG AA contrast in Dark Mode (#262).
- The Privacy Policy and Terms of Use now cover Delete All Data and iCloud deletion, optional feedback and bug report emails, BarnHub Pro subscriptions and Lifetime purchases, and the MIT-licensed source code (#204).
- Invoices and client and horse documents have a right-click (or long-press) menu to Preview, Share or Delete them, so Mac users can do all three. Invoice History gets a + button to generate an invoice, and imports show a progress indicator (#199).

### Bug Fixes

- If saving fails when marking a horse or client inactive on iOS 26, the record stays active on screen.
- Deleting a horse or client document, feed plan item, or invoice now immediately updates its list and parent detail counts without needing to leave and reopen the screen (#291).
- Editing a care visit, vet record, client, transaction, barn note, lesson, reminder, or supply no longer overwrites unsaved form changes if SwiftUI re-runs `.task` after a disappear/reappear cycle (#293).
- Swiping vertically on the Weight Trend chart now scrolls the page on iOS instead of being captured by chart scrubbing (#296).
- Feed Plan, Health Timeline, and Weight Trend show a "Horse Not Found" state and hide add actions if the horse was deleted, and logging a weight after deletion reports that the item was deleted (#280).
- Horse Detail now displays feeding schedule notes alongside structured feed plan entries when both are present (#281).
- Changing the app language in Settings now immediately resyncs scheduled local notifications so pending reminders and summaries use the newly selected language (#290).
- Typing a horse's weight, a feed item's quantity, or a supply's quantity or reorder threshold now saves immediately without needing to dismiss the keyboard first, and feed items require a positive quantity (#292).
- Creating or selecting a horse or client in split view now keeps a visible detail selection, clearing a search filter when needed and preserving the current selection when a new inactive record is added (#295).
- Existing feed plan entries can be removed directly from their edit form, with the standard confirmation and dismissal toast (#276).
- Go and File ▸ New keyboard commands stay disabled while a form sheet is open, preserving unsaved edits (#289).
- Importing a PDF from iCloud Drive or another File Provider now coordinates access before reading and keeps a standalone copy of its bytes, so evicted files can materialize and later source changes cannot invalidate the imported document (#294).
- When a record is deleted while you are editing it, Done and Escape close the form sheet on Mac and iPad, and keyboard and VoiceOver focus move to the notice. A form's Cancel button is disabled while a confirmation or notice is showing, so it can't discard your edits from behind it (#259).
- Export and import notices in Data settings are announced to VoiceOver, stay up for 4 seconds when they report an error, and respect Reduce Motion like other toasts (#260).
- iCloud sync status checks CloudKit directly, rather than requiring iCloud Drive. Imports refresh cached dashboard data even while account status is pending.

- Bulk deletion, All Data export, and restore skip records removed by another window or iCloud sync while the operation is running (#173).
- Deleting a lesson, barn note, feed product, supply, vet record, farrier visit or dentist visit from its edit form no longer flashes the "This item was deleted" notice while the deletion toast closes (#264).
- Horse and client picker placeholders, weight summaries, client status, and horse weight labels follow the app’s selected language (#209).
- The Gemini translation workflow preserves plural forms and substitution rules in the string catalog (#211).
- Confirmation dialogs keep keyboard and VoiceOver focus in the dialog, support Escape, and scroll at larger text sizes. Deleted-record notices announce the deletion and hide the underlying form from assistive technology (#125).
- Discard a pending replacement backup to remove its local copy and return to BarnHub when recovery cannot finish (#121).
- Delivered alerts are cleared from Notification Center after the related task is deleted or completed, including after deletions sync from iCloud (#120).
- CSV imports stop with an error when a row exceeds 4 MiB. All Data backups support attachments up to 25 MB. Restore rejects unsafe CSV paths, and replacement restore checks these limits before deleting records (#115).
- Data transfers now share progress and results across windows. BarnHub prevents overlapping jobs and pauses editing while restoring or deleting barn data (#147).
- The Week calendar shows all-day and midnight events above the hourly grid, and you can open them directly (#142).
- Home Alerts now shows upcoming dentist visits and opens the Dentist Schedule when you select one (#140).
- Delete lessons, barn notes, feed products, and supplies from their edit forms. On Mac, right-click lessons, notes, or feed products to edit or delete them (#138).
- White text on green buttons and the Home banner is easier to read in Dark Mode (#133).
- Delete reminders from the list or edit form on iPhone, iPad, and Mac. Deleting a reminder also clears its scheduled notification (#134).
- Schedule announces the calendar view and what each navigation button does in VoiceOver, and the Mac legend uses matching event icons (#131).
- Home tiles and dashboard rows can grow at accessibility text sizes. VoiceOver can navigate dashboard headings, identify where each See all button leads, and read each finance amount with its label (#129).
- Accounting and Reports totals have higher contrast, read as one item per card in VoiceOver, and stack at accessibility text sizes (#128).
- Camera capture is offered only when available, and the app now declares its camera use for document, horse record, and feed product photos (#123).
- Delete All Data and replacement restores clear temporary exports, cached photos, and recent in-memory diagnostics. On Mac, closing a preview or share sheet removes its temporary files unless you revealed them in Finder (#119).
- One-off lessons appear on Home, the Schedule calendar, and the Lessons Upcoming list using their scheduled date, even when Next Date is unset (#135).
- Supply categories appear in the sortable Supplies table and iPhone list, and supply search now matches category text (#139).
- Delete incorrect weight entries from a horse's Weight Trend history. The chart and current weight update immediately (#144).
- Reports hides locked placeholder charts from VoiceOver and keyboard navigation, describes each category slice, and gives income and expense trends distinct markers (#132).
- Delete an individual transaction from its edit form or the Transactions list, with a confirmation before removal (#143).
- Sync status icons remain legible in the sidebar and on the Home header, failed sync uses a distinct icon, and VoiceOver reads the sidebar status once. The Mac export sheet hides its decorative icon and supports Return and Escape (#130).
- Upcoming one-off and recurring lessons send local notifications and appear in the morning summary. Tapping a lesson alert opens Lessons (#136).
- Tap a vet, farrier, or dentist visit in Schedule or Home to edit it directly, even when the visit has no linked horse (#137).
- Lesson editing hides client assignment for non-Pro users and preserves existing client links when a subscription lapses (#141).
- All Data restore preserves clients with only a last name, their linked records, and zero-amount transactions. Client CSV import also accepts last-name-only clients (#146).
- Horse purchase price editing uses the app's configured currency and saves decimal-pad input as you type (#152).
- iOS and macOS Release builds omit preview fixtures and demo-seeding code (#112).
- TestFlight builds for iPhone and iPad are now signed from the app's entitlements file, so a newly added capability can't be left out of a release, and the signature is checked before upload (#190).
- The welcome screens have Back and a step indicator, and when reopened from Settings can be closed at any step. The Pro offer there now has Restore Purchases, Terms of Use and Privacy Policy, describes the plan you select, and offers the free trial only when you can still use it. Reminder wording no longer mentions iOS on Mac and iPad, and icons grow with larger text (#200).
- Restoring an All Data backup keeps the time of each barn note instead of moving it to noon. Backups made with earlier versions don't contain that time (#175).
- `deploy.sh` rejects unknown options instead of starting a deploy, has `--help`, refuses a dirty git tree, runs tests before raising the build number, and keeps the new number when one platform already uploaded it (#189).
- Invoice and contract generators are properly sized on Mac, the invoice "To" date can't precede "From", and sharing an invoice again no longer saves a duplicate. Liability waivers no longer require a horse, and other contracts offer Assign Horses when the client has none (#197).
- On Mac and iPad, clicking a horse or client in the sidebar now opens it correctly right after launch and after resizing the window on another tab, and the sidebar keeps that record highlighted (#160).
- Closing a form right after saving no longer closes the next form you open, and a message that follows another now stays up for its full time (#163).
- Buying and restoring BarnHub Pro can no longer start twice from repeated taps. Cancelling the payment sheet during onboarding no longer shows an error, failed and awaiting-approval purchases now say so, Try Again selects a plan on the welcome screens, and closing right after a purchase no longer dismisses twice (#165).
- If saving fails while BarnHub merges synced reminders, the unsaved changes are now undone instead of blocking later reminder updates. While reminders are waiting to be processed, the morning summary is left as it was and scheduled alerts stay within the system limit (#170).
- Restoring an All Data backup keeps the time of a lesson's next date instead of moving it to noon. Backups made with earlier versions don't contain that time (#151).
- If BarnHub can't open its data store, a full-screen warning now replaces the app. Before, tapping Retry on iPhone or iPad could dismiss the warning and let you enter records that would be lost (#166).
- Reminders and notifications are no longer updated while an import, restore or Delete All Data is still running, and Delete All Data can't be left with old notification history (#169).
- Restoring a backup no longer mistakes different photos or scans saved on the same day, or an invoice generated again, for one you already have, which could leave one out and copy another (#174).
- Tests: `scripts/test.sh` UI runs now include the Delete All Data and amount entry regression tests, which run on sample data and no longer touch the simulator's saved data (#182).
- Clients: the search bar no longer appears on the free upgrade screen, search matches phone numbers, and empty results and all-inactive lists say so. Show Inactive appears only when there are inactive clients. Manage Horses explains an empty list, hides inactive horses unless already assigned, and labels them (#198).
- Adding a feed item for a horse that was deleted meanwhile, such as on another device, no longer saves a hidden orphaned entry, and a deleted feed product can no longer be saved to a feed plan. Edit forms now also notice a record deleted elsewhere after they had already loaded it (#157).
- Deleting a client or horse on one device no longer deletes transactions or lessons that another device added to it before syncing; they are kept without the client or horse (#172).
- Deleting a horse or feed product while BarnHub is making its list thumbnail no longer risks a crash, and a failed thumbnail save no longer holds up reminders or saves other edits early (#176).
- If saving fails while assigning a horse to a client, generating an invoice, or adding your first horse, BarnHub now undoes the change and shows an error instead of reporting success or saving it later (#177).
- Health Timeline accepts decimal weights using comma or period separators and shows a translated error for invalid or nonpositive entries (#156).
- Manage Subscription in Mac Settings now opens Apple's subscription management page (#158).
- Tapping Home or Accounting in the sidebar now returns to that tab's root page (#159).
- All Data backups stay restorable when later versions add CSV files or columns: the integrity check no longer requires a backup to match the current layout exactly (#150).
- On iPad and Mac, tapping a reminder notification or opening a BarnHub link now closes an open form so you see the destination. Menu shortcuts are turned off during the welcome screens, so they can no longer leave navigation stuck (#162).
- Onboarding's notification step stays put while the permission prompt is open: Turn on reminders can't be tapped twice, and answering the macOS prompt after moving on no longer sends you back to the first-horse step (#164).
- The iCloud sync status no longer gets stuck on "Syncing…", and repeated account notifications for the same Apple Account no longer clear the last sync time, hide a failed sync or skip refreshing downloaded changes (#168).
- Payment History can be opened for clients with five or fewer transactions, and a client's Active/Inactive status is translated (#196).
- Deleting a stored invoice now asks for confirmation, and invoice and document screens say when the client or horse was deleted (#199).
- The Horses list no longer says you have no horses when a search finds nothing or every horse is inactive; it shows "no results", or a Show Inactive button. Horse Detail's Active/Inactive status is now translated (#202).
- The Upgrade to Pro screens scroll on small screens and with large text, and no longer stretch across wide windows. The plan comparison fits longer translations, the free trial is offered only when you can still use it, Pro owners see that they already have Pro, and locked Invoices and Documents screens have titles (#201).
- Settings shows every currency name, and the Mac paywall's Close button, in your language. Lifetime PRO owners no longer see Manage Subscription unless a subscription is still active, and feedback sent from an iPad says iPadOS (#206).
- The Mac step of `scripts/test.sh` reliably refuses to start while BarnHub is open, instead of sometimes skipping that check under `pipefail` (#191).
- Delete All Data's Keep Documents choice now says that horses without saved documents, including their profile photos, and feed photos are still deleted (#203).
- Boarding agreements let you set an optional late fee in your selected currency. Leave the field blank to omit the late-fee clause (#208).
- On Mac, Generate Invoice and Generate Contract produce real PDFs instead of empty files. An empty PDF now shows an error rather than being saved or shared, including when you open an empty invoice saved by an earlier version (#108).
- CSV imports and All Data restores report file read errors, including iCloud Drive failures. An additive restore rolls back the records it added if a file cannot be read (#148).
- Deleting records or marking a horse or client inactive now shows an error if saving fails and restores any records affected by the failed action (#149).
- On Mac, reopen the main window from the Dock, Window menu, Go menu or File menu, even while Settings is open (#161).
- Reminder alerts and the morning summary now follow a time-zone change or a new day while BarnHub stays open, instead of waiting for you to edit something or return to the app (#171).
- On Mac, the Settings window uses the appearance you chose (Light, Dark or System), as the main window does (#167).
- CSV exports protect against formulas after whitespace or line breaks. Import and restore preserve the original text (#114).
- Bug report logs omit filenames and deep-link hosts and redact local paths (#116).
- VoiceOver announces toasts and identifies currency fields by name. Error messages stay visible for four seconds, and status icons distinguish errors from successes (#126, #127).
- Schedule events support keyboard activation, calendar dates and appointments have fuller VoiceOver labels, and the calendar scales with larger text and uses higher-contrast event chips (#124).
- Onboarding now describes the monthly trends and category breakdowns available in BarnHub Pro reports (#210).
- The filled BarnHub Pro buttons on Clients, the locked-feature "View Plans" prompt and the paywall's purchase button no longer show an extra grey border on Mac (#272).

### Privacy and security

- The iOS and macOS privacy manifests declare file metadata access for imports and restores, and the free-space check before a replacement restore (#258).
- Both apps include an Apple privacy manifest. Bug reports show the diagnostic preview by default so you can see free disk space before sharing it (#122).
- The manual CI workflow uses read-only repository permissions and pins actions to verified commits (#117).

### Fixes

- Sample-data and unsigned builds (UI tests and screenshots) no longer crash at launch: BarnHub checks the iCloud account only when it is using the CloudKit store (#269).
- VoiceOver reads the name of an amount or cost field once instead of twice (#269).

## 1.7.2

### Improvements

- Saving changes and importing iCloud updates scan notification candidates in the background, keeping BarnHub responsive with long care histories (#102).
- Long-running schedules skip past occurrences efficiently, and cancelling a large import of an All Data backup rolls back records in batches.

### Bug Fixes

- Keep Documents preserves horse and client documents added after a backup, even if a replacement restore is interrupted and resumed (#101).
- Forms keep edits visible when saving fails. Import and currency handling tolerate out-of-range values.
- Home and Schedule refresh after iCloud imports, and overlapping transfers keep the sync indicator active.
- Opening BarnHub after a scheduled alert no longer triggers a second reminder for the same day.
- Replacement restores check that the staged backup can be imported before deleting existing data.
- iCloud sync status stays paused after a failed transfer until that direction recovers, even if the opposite direction syncs successfully (#99).
- Recurring reminders keep their series across iCloud sync and All Data backups. Reopening a completed reminder keeps an edited successor, and independent reminders with the same name stay separate (#100).
- All Data exports include an integrity manifest. BarnHub checks the backup before replacing records and can resume an interrupted replacement on the same device (#101).

## 1.7.1

### Improvements
- The Horses list shows its Show Inactive button only when you have inactive horses, and a toast says what the list now shows when you tap it (#93).

### Bug Fixes
- The iCloud sync icon on Home is easy to see again in iOS light mode (#94).
- Un-checking a recurring reminder on a later day than you checked it now removes the next occurrence it created, instead of leaving a duplicate.
- On Mac, the Schedule's Day/Week/Month picker no longer overlaps the color legend in longer languages such as Italian.

## 1.7.0

### New Features
- **Big screens and iPhone Duo** — two-column layouts on iPad, iPhone Duo and Mac with lists beside details, sortable Transactions and Supplies tables, and layouts that follow the iPhone Duo's fold (#13, #18–#27).
- **A more native Mac app** — Settings window, File ▸ New, row menus, tooltips, and add/edit forms as sheets.
- **Restore All Data** — restore an All Data export folder from Settings, adding what's missing or deleting everything first (#79, #84, #86, #87).
- **Complete All Data export** — every record type plus photos, documents and invoice PDFs, linked by ID (#55, #72).
- **Deep links** — the `barnhub` URL scheme opens the app from links and notification taps (#80).

### Improvements
- Finished translations for onboarding, paywall and photo strings, plus localized PDF labels, dates and currency (#12, #53, #60, #68).
- Faster screens that fetch only what they show; smaller photos with cached thumbnails (#40, #48).
- Notifications stay under iOS's limit and recurring reminders recur (#38).

### Bug Fixes
- Documents open in Quick Look instead of a blank sheet (#66).
- Invoices open on the Mac (#82).
- Correct invoice totals, date ranges, report periods and Unpaid amounts (#53, #60).
- CSV import and export work across time zones and locales (#44).
- Ask before deleting clients and all data; fixed Mac crashes and the macOS 14 onboarding crash (#27, #43).

## 1.6.2

### New Features
- **Report a Bug** — send a bug report from Settings with app, device, sync status, and recent error details attached automatically (no personal data), so support can help faster.

### Bug Fixes
- **Edit vet records** — tap any vet record on a horse's page to change or delete it. Farrier and dentist visits can now be edited and deleted the same way. Previously these records could only be added.
- **iCloud sync on Mac** — the Mac app can now receive push updates from iCloud, so changes made on iPhone appear without relaunching.
- **iCloud sync on iPhone** — enabled background updates so changes from other devices arrive while the app isn't open.

## 1.6.0

### New Features
- **Mac App** — BarnHub is now available on macOS with a dashboard home screen, responsive layouts, and a hierarchical sidebar that reveals horse, client, and schedule sub-pages for quick navigation.
- **iPad Dashboard** — summary widgets on the home screen give iPad users an at-a-glance view of their barn.
- **Feed Planning** — build reusable feed plans per horse with inline product creation, a wider layout, and a cleaner sheet-based entry flow.
- **Horse Documents & Gender** — attach documents to individual horses and record gender on the horse profile.
- **Equine Dentist Tracking** — schedule and log equine dentist visits alongside vet and farrier appointments.
- **Full Localization** — complete translation coverage across all 9 supported languages with reactive in-app language switching (no restart).

### Improvements
- Day / Week / Month calendar toggle on the Schedule page.
- Light-mode and responsive layouts tuned for macOS across client, horse, and home views.
- Consistent empty-state centering on macOS and iPad.

### Bug Fixes
- Fixed duplicated value rendering in form number fields.
- Fixed feed entry sheet not rendering on macOS.
- Fixed sidebar sub-item highlighting and widened the macOS sidebar to fit longer labels.
- Removed an unnecessary restart prompt when switching languages.

## 1.3.0

### New Features
- **Document Storage** (Pro) — upload PDF contracts, photograph signed agreements with your camera, or pick photos from your library and attach them to any client's profile. Browse, share, and delete documents from the new Documents section on each client page.

### Code Quality
- Extracted generic model lookup helper across all edit views
- Single-pass report data aggregation replaces 7 scattered computed properties
- Added accessibility labels to decorative images across 6 views

## 1.2.0

### New Features
- **Push Notifications** — get notified when reminders, vet appointments, and farrier visits are due. Morning summary at 7 AM shows overdue tasks and today's schedule. Notifications are automatically scheduled when you create or edit reminders and appointments.
- **Contract Templates** (Pro) — generate professional boarding agreements, liability waivers, and care agreements as shareable PDFs directly from a client's profile. Includes client info, horse details, terms and conditions, and signature blocks.

### Improvements
- **Better Accessibility** — income/expense transactions now show direction arrows alongside colors, supply stock badges show distinct "Out" vs "Low" labels with warning icons for color-blind users
- **Dynamic Type Support** — reports empty state uses semantic fonts that scale with your accessibility settings
- **Smoother Saves** — improved save-and-dismiss behavior across all edit screens with proper cancellation handling

### Bug Fixes
- Fixed toast notification auto-dismiss that could interfere with view cancellation
- Fixed potential crash from force-unwrapped URL constants
- Unified vet and farrier schedule row layouts for consistent appearance

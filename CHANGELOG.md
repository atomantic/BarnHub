# Changelog

## Unreleased

### Improvements

- Reminders, Lessons and Barn Notes load only the records they are showing, so they stay quick as barn history grows (#186).
- On Mac, Horse Detail shows medical notes and feeding in the right column, as on iPad, so the two columns are more even (#154).
- The Mac app download is about half the size: sample-data photos and the StoreKit test configuration no longer ship in release builds (#192).
- Tap a client's phone number, emergency number or email to call or write. Tap a transaction on a client to edit it or mark it paid. Payment History now shows the balance first, and an empty Horses section has a Manage Horses button (#196).
- The feed item form has a single Add or Save button in the toolbar, and the Feed Plan's removal confirmation uses the same toast as the rest of the app. Weight cards and history use the shared card style (#155).
- Reports loads only the transaction fields it shows, totals income, expenses and categories in one pass, and keeps monthly trend points stable while the chart redraws (#187).
- The Privacy Policy and Terms of Use now cover Delete All Data and iCloud deletion, optional feedback and bug report emails, BarnHub Pro subscriptions and Lifetime purchases, and the MIT-licensed source code (#204).
- Invoices and client and horse documents have a right-click (or long-press) menu to Preview, Share or Delete them, so Mac users can do all three. Invoice History gets a + button to generate an invoice, and imports show a progress indicator (#199).

### Bug Fixes

- Invoice and contract generators are properly sized on Mac, the invoice "To" date can't precede "From", and sharing an invoice again no longer saves a duplicate. Liability waivers no longer require a horse, and other contracts offer Assign Horses when the client has none (#197).

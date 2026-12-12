# Recurring reminder sync checks

Use two signed devices with the same test iCloud account and disposable BarnHub data. Run the same build on both devices. The CloudKit environment for that build needs the additive Reminder fields introduced in schema V2.

1. Create a daily reminder and wait for it to appear on both devices. Create a separate reminder with the same title, horse, frequency, and expected successor date.
2. Take both devices offline. Complete the first reminder on each device and edit the notes on each generated successor with different text.
3. Reconnect device A and then device B. After synchronization, both devices should show the original completed reminder, one successor containing both notes, and the independent reminder. Repeat with a fresh series and reconnect B first.
4. Use a successor due tomorrow and enable notifications on both devices. On each device, inspect pending notification requests from a debug build. Expect one request for the successor occurrence and a separate request for the independent reminder.
5. Undo completion on the device that reconnected second. The edited successor should remain. Repeat with a fresh series and leave both generated successors untouched. Undo should remove the generated successor on both devices.
6. Complete successive monthly occurrences in a series anchored on January 31. Expect the last day of February followed by March 31. Export All Data, restore into an empty test store, and verify that the next occurrence and undo still follow the restored series.

Legacy reminders with an existing shared notification key use that key when their series is first identified. Give a legacy reminder with no key a chance to sync after its first use on one device before taking both devices offline. Older backups contain no predecessor links. Restored reminders from those backups can start their own identified series.

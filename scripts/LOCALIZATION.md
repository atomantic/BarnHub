# Localization Workflow (Gemini-assisted)

The app uses Xcode String Catalogs (`BarnHub/Localizable.xcstrings`) with English as the source language and 8 target locales:

| Locale | Language |
|--------|----------|
| `de` | German |
| `fr` | French |
| `nl` | Dutch |
| `sv` | Swedish |
| `es-ES` | Spanish (Spain) |
| `es-MX` | Spanish (Mexico) |
| `pt-BR` | Portuguese (Brazil) |
| `it` | Italian |

## Bulk-translate via Gemini

**Step 1 — Extract**
```bash
python3 scripts/extract_for_gemini.py
```
Outputs:
- `scripts/strings_for_translation.json` — structured string list
- `scripts/GEMINI_PROMPT.txt` — ready-to-paste Gemini prompt

**Step 2 — Translate**
- Open [gemini.google.com](https://gemini.google.com) (use Gemini 2.5 Pro for best quality)
- Paste the full contents of `scripts/GEMINI_PROMPT.txt`
- Copy the JSON response → save as `scripts/gemini_translations.json`

**Step 3 — Import**
```bash
python3 scripts/import_from_gemini.py
```
Updates eligible entries in `BarnHub/Localizable.xcstrings` in place.

**Step 4 — Verify & build**
```bash
xcodebuild build -project BarnHub.xcodeproj -scheme BarnHub \
  -destination 'platform=iOS Simulator,name=iPhone 17' CODE_SIGNING_ALLOWED=NO
```
Spot-check a few strings in Xcode's String Catalog editor.

## Notes

- Pure format-reordering strings (`%.0f %@`, `%@ – %@`, etc.) are copied as-is to all locales — they have no translatable text
- The Gemini scripts skip a key if any locale has `variations` or `substitutions`. Edit those keys directly in `BarnHub/Localizable.xcstrings` to preserve each locale's plural rules and substitution formats. This includes `^[%lld client](inflect: true)` and `^[%lld horse](inflect: true)`, which use explicit `variations.plural` entries because `appLocalized` does not apply SwiftUI's automatic grammar inflection.
- Extraction reports how many structured keys it skipped. Import warns if a Gemini response still includes any of those keys.
- `$0` / `$0.00` — currency format placeholders, Gemini will keep them unchanged
- Use `Locale`-aware formatters for currency/weight/date — already done in the app
- Consider RTL layout pass if Arabic (`ar`) or Hebrew (`he`) are added later

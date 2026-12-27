"""Run with python3 -m unittest discover -s scripts -p test_gemini_localization.py."""

import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


class GeminiLocalizationTests(unittest.TestCase):
    def test_bulk_translation_preserves_structured_keys(self):
        source_scripts = Path(__file__).resolve().parent
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            scripts = root / "scripts"
            scripts.mkdir()
            for name in ("extract_for_gemini.py", "import_from_gemini.py", "xcstrings.py"):
                shutil.copyfile(source_scripts / name, scripts / name)
            catalog = root / "BarnHub" / "Localizable.xcstrings"
            catalog.parent.mkdir()

            plural_key = "^[%lld horse](inflect: true)"
            substitution_key = "You have %lld overdue tasks and %lld tasks due today."
            translated = {"state": "translated", "value": "%lld Pferde"}
            entries = {
                plural_key: {"localizations": {"de": {
                    "variations": {"plural": {"other": {"stringUnit": translated}}}
                }}},
                substitution_key: {"localizations": {"en": {
                    "stringUnit": {"state": "translated", "value": "%#@overdue@ and %lld"},
                    "substitutions": {"overdue": {
                        "argNum": 1, "formatSpecifier": "lld",
                        "variations": {"plural": {"other": {"stringUnit": translated}}},
                    }},
                }}},
                "Feed": {"comment": "Transaction category"},
            }
            catalog.write_text(json.dumps({"sourceLanguage": "en", "strings": entries}))

            extraction = self.run_script(scripts / "extract_for_gemini.py")
            self.assertIn("Skipped 2 structured keys", extraction)
            request = json.loads((scripts / "strings_for_translation.json").read_text())
            self.assertEqual(request["strings"], [
                {"key": "Feed", "en": "Feed", "comment": "Transaction category"},
            ])
            self.assertNotIn("inflect: true", (scripts / "GEMINI_PROMPT.txt").read_text())

            response = {
                plural_key: {"de": "old flat plural", "fr": "new flat plural"},
                substitution_key: {"en": "old flat substitution", "de": "new flat substitution"},
                "Feed": {"de": "Futter"},
            }
            (scripts / "gemini_translations.json").write_text(json.dumps({"translations": response}))
            result = self.run_script(scripts / "import_from_gemini.py")
            updated = json.loads(catalog.read_text())["strings"]
            for key in (plural_key, substitution_key):
                self.assertIn(f"WARNING: Skipped Gemini translations for structured key {key!r}", result)
                self.assertEqual(updated[key], entries[key])
            self.assertEqual(updated["Feed"]["localizations"]["de"]["stringUnit"], {
                "state": "translated", "value": "Futter",
            })

    def run_script(self, path):
        return subprocess.run(
            [sys.executable, str(path)], check=True, capture_output=True, text=True,
        ).stdout


if __name__ == "__main__":
    unittest.main()

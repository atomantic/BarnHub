"""Shared string catalog checks for the Gemini bulk translation scripts."""


def has_structured_localizations(localizations):
    return any(
        "variations" in localization or "substitutions" in localization
        for localization in localizations.values()
    )

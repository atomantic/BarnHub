# Release to TestFlight

Build, archive, and upload to TestFlight locally.

## Instructions

1. **Pre-flight checks**:
   - `./deploy.sh` runs the unit tests (`./scripts/test.sh`) and stops if they fail. The UI screen walk (`./scripts/test.sh --all`) is a rare audit, not part of each release
   - Run `git status` to ensure working tree is clean (no uncommitted changes)
   - If there are uncommitted changes, ask the user to commit first (`./deploy.sh` refuses to run with any)

2. **Run the deploy script**:
   - Execute `./deploy.sh` from the project root
   - This will: run ./scripts/test.sh, increment the build number, then archive, export and upload to TestFlight for **both** iOS (`.ipa`) and macOS (`.pkg`), with a 60-second wait between the two uploads
   - To release one platform, use `./deploy.sh --ios` or `./deploy.sh --macos`
   - If tests already passed in this session, the user may want `./deploy.sh --skip-tests` (combines with the platform flags)
   - Optional before release: the signed iPhone + Mac check in `docs/cloudkit-release-checklist.md`

3. **Monitor the upload**:
   - Watch for "UPLOAD SUCCEEDED" in the output, once per platform (the script ends with "Build N submitted to TestFlight" only when every upload worked)
   - If you see "Checksums do not match" errors, the upload is retrying due to network issues — wait or suggest the user retry later
   - If you see "UPLOAD FAILED", check the error message for validation issues (missing Info.plist keys, etc.)
   - If a later step fails after one platform uploaded, the script keeps the new build number and prints the `git commit` command for it; commit it before deploying again

4. **Post-upload**:
   - The deploy script auto-commits the build number bump
   - Push the build number bump: `git push`
   - Inform the user the build should appear in TestFlight within 5-10 minutes
   - Provide the TestFlight link: https://appstoreconnect.apple.com/apps/6760518680/testflight

5. **If deploy.sh doesn't exist or .env is missing**:
   - Create `.env` from `.env.example`
   - Fill in the App Store Connect API key ID, issuer ID and the path to your `.p8` key file
   - See the `ios-app-store-connect-setup` skill for full setup details

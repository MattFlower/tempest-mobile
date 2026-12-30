# Commands for the Tempest phone app. `just` alone lists them.
#
# The usual loop:
#   just check          before a commit: format check, tests, Simulator build
#   just sim            build the app and run it in the Simulator
#   just phone          build the app and run it on your iPhone (cable or Wi-Fi)
#   just xcode          open the project in Xcode instead

simulator := env("TEMPEST_SIMULATOR", "iPhone 18 Pro")
# Your iPhone's name as `just devices` lists it, e.g. TEMPEST_PHONE="My iPhone".
phone := env("TEMPEST_PHONE", "")
companion := env("TEMPEST_COMPANION_BIN", justfile_directory() / "../tempest3/target/debug/tempest-companion")

bundle := "net.gotempest.Mobile"
project := "ios/Tempest.xcodeproj"
xcodebuild := "xcodebuild -project " + project + " -scheme Tempest -skipPackagePluginValidation -disableAutomaticPackageResolution"

[private]
default:
    @just --list --unsorted

# --- Every day ---

# Everything CI checks: formatting, tests, and a Simulator build.
check: lint test build

# Run the package's tests (fast, no Simulator, no daemon).
test:
    cd ios/Packages/TempestKit && swift test

# Also run the tests against a real tempest-companion (build it first: `just companion`).
test-integration:
    cd ios/Packages/TempestKit && TEMPEST_COMPANION_BIN="{{ companion }}" swift test

# Build tempest3's daemon for the integration tests (writes only under its target/).
companion:
    cd ../tempest3 && cargo build -p tempest-companion

# Rewrite every Swift file in the project's format.
format:
    xcrun swift-format format --in-place --recursive ios

# Check formatting without changing anything.
lint:
    xcrun swift-format lint --strict --recursive ios

# --- The Xcode project ---

# Make ios/Tempest.xcodeproj from ios/project.yml. Run after adding files or editing project.yml.
generate:
    cd ios && xcodegen generate

# Open the project in Xcode. Pick your iPhone or a Simulator at the top, then press ⌘R.
xcode: generate
    open {{ project }}

# --- The Simulator (an iPhone on your Mac's screen) ---

# Build for the Simulator, unsigned, as CI does.
build: generate
    {{ xcodebuild }} -destination 'generic/platform=iOS Simulator' \
      -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO build

# Build, install and start the app in the Simulator. Extra words are launch arguments.
sim *args: generate
    {{ xcodebuild }} -destination 'generic/platform=iOS Simulator' \
      -derivedDataPath build/DerivedDataSigned \
      CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build
    xcrun simctl bootstatus "{{ simulator }}" -b
    # Show its window, where this Xcode has a Simulator app. Without one, look
    # with `just sim-screenshot`, or run from Xcode (`just xcode`).
    -open -b com.apple.iphonesimulator 2>/dev/null
    xcrun simctl install "{{ simulator }}" build/DerivedDataSigned/Build/Products/Debug-iphonesimulator/Tempest.app
    xcrun simctl launch --terminate-running-process "{{ simulator }}" {{ bundle }} {{ args }}

# Save a picture of the Simulator's screen (default: ~/Desktop/tempest.png).
sim-screenshot path="~/Desktop/tempest.png":
    xcrun simctl io "{{ simulator }}" screenshot {{ path }}

# Switch the Simulator between light and dark.
sim-appearance mode="dark":
    xcrun simctl ui "{{ simulator }}" appearance {{ mode }}

# Set the Simulator's text size: large is the default, accessibility-extra-large is very big.
sim-text-size size="large":
    xcrun simctl ui "{{ simulator }}" content_size {{ size }}

# Remove the app from the Simulator (its paired Macs go with it).
sim-uninstall:
    xcrun simctl uninstall "{{ simulator }}" {{ bundle }}

# Turn the Simulator off.
sim-stop:
    xcrun simctl shutdown "{{ simulator }}"

# --- Your iPhone ---

# List the iPhones and Simulators this Mac knows, with the names to use.
devices:
    xcrun devicectl list devices

# Build, install and start the app on your iPhone. Needs TEMPEST_PHONE (see `just devices`).
phone: _need-phone generate
    # Built for this phone by name, not for any iPhone: only then does Xcode
    # register a new one with the team and put it in the profile.
    {{ xcodebuild }} -destination "platform=iOS,name={{ phone }}" \
      -derivedDataPath build/DerivedDataDevice \
      -allowProvisioningUpdates -allowProvisioningDeviceRegistration build
    xcrun devicectl device install app --device "{{ phone }}" \
      build/DerivedDataDevice/Build/Products/Debug-iphoneos/Tempest.app
    xcrun devicectl device process launch --terminate-existing --device "{{ phone }}" {{ bundle }}

# Start the app on your iPhone and print what it logs, until ctrl-C.
phone-console: _need-phone
    xcrun devicectl device process launch --terminate-existing --console --device "{{ phone }}" {{ bundle }}

# Remove the app from your iPhone.
phone-uninstall: _need-phone
    xcrun devicectl device uninstall app --device "{{ phone }}" {{ bundle }}

[private]
_need-phone:
    @test -n "{{ phone }}" || { echo 'Set TEMPEST_PHONE to your iPhone'"'"'s name from `just devices`, e.g. TEMPEST_PHONE="My iPhone" just phone'; exit 1; }

# --- The Mac side, for looking at what the phone asked ---

# Follow the companion daemon's log (Tempest Dev's by default; `just companion-log tempest` for the real app).
companion-log app="tempest3-dev":
    tail -f ~/.config/{{ app }}/companion/companion.log

# --- Housekeeping ---

# Fetch the packages named in Package.resolved (after changing a version in project.yml).
resolve: generate
    xcodebuild -resolvePackageDependencies -project {{ project }}

# Delete build output.
clean:
    rm -rf build ios/Packages/TempestKit/.build

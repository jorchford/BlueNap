# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [2.6.1] - 2026-12-16

### Added
- **Auto-Block All Scheduled Wakes Guard (`com.needai.bluenap.wakeguard`)**:
  - Added an **Auto-Block All Scheduled Wakes** switch in the **Schedule** tab backed by a native root `LaunchDaemon` (`WatchPaths` on `/Library/Preferences/SystemConfiguration/com.apple.AutoWake.plist` + 30-minute fallback sweep, no `/etc/sudoers` modifications) that automatically logs and cancels re-registered hidden macOS wake alarms (`pmset schedule cancelall`), with an optional setting to also cancel repeating rules (`pmset repeat cancel`).
  - Added a one-click **Clear All Now** action (backing up active schedules into BlueNap's Backup Trash before clearing) and live **Power Nap & Wake for Network (`womp`)** status badges with one-click disable/restore controls.
- **Scheduled Wake & Startup Causes Analyzer (`唤醒原因`)**:
  - Added an on-demand **Wake Causes** panel inside the **Schedule** tab that parses `pmset -g log` inside `autoreleasepool` and correlates `DarkWake` / `FullWake` events with preceding `Wake Requests` (`*process=... info="..."`) to surface Top Wake Culprits, per-event timestamps, battery/duration metadata, and auto-blocked guard history (`/Library/Logs/BlueNapWakeGuard.log`).
  - Expanded built-in plain-language explanations for hidden `user-invisible` macOS alarms (`osanalytics.hardhighengagementtimer`, `calaccessd.travelEngine`, `MobileAccessoryUpdater`, `CSPNEvaluation`, `StatusKit`, `mDNSResponder`, `acmd`, etc.) and added a prominent **User-Invisible** badge on hidden schedule rows.

## [2.6.0] - 2026-12-16

### Added
- **macOS Scheduled Tasks Center (`pmset` + `LaunchAgents` + `Crontab`)**:
  - Added a dedicated **Schedule (定时)** preferences tab and status bar shortcut (`Scheduled Tasks…`) to manage hidden macOS scheduled tasks in one place.
  - **Power Schedules (`pmset`)**: In-memory reading via `IOPMCopyScheduledPowerEvents()` and `com.apple.AutoWake.plist` for repeating startup/wake/sleep/shutdown/restart rules and one-time hardware/system auto-wake alarms, with human-friendly descriptions for hidden `com.apple.alarm.user-invisible-*` wakes.
  - **Timed `LaunchAgents` / `LaunchDaemons`**: Surfaces `StartInterval` and `StartCalendarInterval` launchd timers with exact `.plist` and target binary locations, Reveal in Finder, and Copy Path.
  - **User `Crontab` Management**: Lists user `crontab -l` and read-only `/etc/crontab` entries, supports pausing via safe `# [BlueNap-Disabled]` comments, adding new cron jobs directly from the UI, and locating referenced scripts in Finder.
  - **Lossless Disable & Backup Trash**: Supports turning off, moving to an in-app Backup Trash, one-click restoration (auto-preserving opposite repeating `pmset` slots and rolling expired one-time schedules forward cleanly), and permanent deletion.
- **Enhanced Startup Programs Manager (`启动项`)**:
  - Added a dedicated **Startup (启动项)** tab and status bar shortcut (`Startup Programs…`) covering `~/Library/LaunchAgents`, `/Library/LaunchAgents`, `/Library/LaunchDaemons`, and app-embedded `/Applications/*.app/Contents/Library/{LoginItems,LaunchAgents,LaunchDaemons}`.
  - **Dual Exact File Location Reveal**: Shows both configuration/bundle path (`Plist:` / `Bundle:`) and resolved executable/script path (`Target:`) with one-click Reveal in Finder and Copy Path, plus automatic detection and highlighting of broken/orphan leftovers whose target binary no longer exists.
  - **Safe Backup Vault**: Disabling or deleting standalone plist startup items archives the original `.plist` bytes in BlueNap's local vault for one-click restoration to the exact original path; app-embedded login items toggle safely via `launchctl` without modifying signed `.app` bundles.

### Fixed & Optimized
- **Memory Optimization & Clean Background Relaunch (~9.3 MB Resident Footprint)**:
  - Switched Schedule and Startup lists to `LazyVStack`, eliminated nested `.ultraThinMaterial` blur layers on list cards (reducing `CoreAnimation` footprint from 11 MB / 661 layers to 1.6 MB / 99 layers), replaced eager `NSWorkspace.shared.icon(forFile:)` bitmap loading with lightweight vector symbols, and switched runtime scanning from `launchctl print` (~500 KB) to `launchctl list` (~8 KB) inside `autoreleasepool`.
  - Clicking **Exit to Background** (or triggering auto-hide) now seamlessly spawns a fresh headless `--hidden` daemon via `NSWorkspace.shared.openApplication` before terminating the GUI-warmed process, completely reclaiming SwiftUI / Metal / CoreSVG / CoreNLP framework memory (38 MB → **9.3 MB**).
- **Localization & Swift 6 Strict Concurrency**:
  - Wrapped all 17 bare string literals in `BluetoothPreferencesTab` and `Gateway:` in `WiFiProfileCardView` with `NSLocalizedString` so runtime language switching displays 100% localized text across Simplified Chinese, Traditional Chinese, English, and Japanese.
  - Resolved all 17 Swift 6 `@MainActor` closure isolation warnings in `SchedulePreferencesTab` (0 compiler warnings, 0 `swiftlint --strict` violations across 51 files).

## [2.5.5] - 2026-12-09

### Fixed
- **Fix Wi-Fi Auto-Binding Apply Crash on Background Thread**:
  - Removed `@MainActor` isolation from `extension Bundle` in `Localization.swift` (keeping `@MainActor` only on `isSwizzled` and `setupLocalizationSwizzling()`), so `Bundle.customLocalizedString(forKey:value:table:)` can be safely called from background threads such as `WiFiAutoBindingService.restoreDHCP(serviceName:ssid:)` without triggering a `_dispatch_assert_queue_fail` crash.

## [2.5.4] - 2026-12-07

### Fixed
- **Fix BLE HID Mouse/Keyboard Permanent Lockout & Wake Reconnection (ref #1)**:
  - Fixed a CoreBluetooth UUID cache pollution bug where `IOBluetoothDevice.peer.identifier` could overwrite the real BLE HID `CBPeripheral.identifier` in `cachedLEPeripheralIDs`, causing wake re-arm (`connect(_:options:)`) to target a non-existent phantom UUID while the real peripheral remained stuck with `DoNotAutoConnect`.
  - Added `retrievePeripheralsWithTags:completion:` discovery (`_HID_DEVICE_`, `HasBuiltinServices`, `DoNotAutoConnect`) and self-healing recovery on wake and launch so any paired BLE HID peripheral still tagged `DoNotAutoConnect` is automatically re-armed regardless of `wasConnected`, `bluetoothWakeAction`, or current sleep mode.
  - Fixed premature `leWakeRearmAddresses` removal when `CBCentralManager` had not yet reached `.poweredOn` on wake, and deferred re-arming until `.poweredOn`.
  - Fixed `didConnect` immediately calling `cancelPeripheralConnection` on wake before `BTLEServer` took over the HID service; BlueNap now triggers `openConnection()` handoff and holds the client session for 1.2s–2.7s before releasing.
  - Cancelled in-flight `.connecting` sleep attachments in `stopSleepReconnectGuard()`, persisted `leWakeRearmAddresses` to `UserDefaults`, and disabled `NSSupportsAutomaticTermination` / `NSSupportsSuddenTermination` so macOS does not terminate BlueNap in the background and cancel pending wake reconnects.
  - Fixed Bluetooth device list not appearing on initial Settings open until toggling the HID switch, and deduplicated paired devices by normalized address.

## [2.5.3] - 2026-12-06

### Fixed
- **Zero-Latency CoreBluetooth LE Sleep Guard & Sliding-Window Reconnect Protection (ref #1)**:
  - Replaced the per-sleep hard cap (`maxSleepReconnectDisconnects = 6`) in `PowerStateManager` with a 5-second sliding-window burst guard (up to 8 disconnects per 5s window, `0.12s` cooldown), allowing targeted BLE HID peripherals (such as Xiaomi RC001) to be blocked across an entire overnight sleep without hitting a permanent cutoff that let the 7th reconnect trigger a full wake.
  - Added direct `CBCentralManager` LE connection-event registration (`registerForConnectionEventsWithOptions:` via `kCBConnectionEventMatchingOptionPeripheralUUIDs`) and persistent BLE UUID caching during sleep, eliminating the ~720 ms `IOBluetooth` notification lag and attaching/force-disconnecting before BLE HID activity can escalate `DarkWake` to `FullWake`.
  - Prioritized CoreBluetooth active/recent peripheral lookup in `disconnectDevice`, added single-retry recovery when a stale `didDisconnectPeripheral` races with session attachment while the system LE link remains active, and cancelled pending wake-rearm requests (`cancelPendingWakeReconnects`) before entering sleep.

## [2.5.2] - 2026-12-06

### Fixed
- **Fix BLE HID Force-Disconnect Session Attachment & MainActor Callback Crash (ref #1)**:
  - Fixed a crash in `BluetoothService.handleBluetoothDeviceConnected(_:device:)` where `IOBluetooth` invokes connect notifications on `com.apple.bluetooth.iobluetooth.coordinatorQueue` rather than the main thread; marked the ObjC callback `nonisolated` and hopped safely to `@MainActor`.
  - Fixed `CBCentralManager.cancelPeripheralConnection:options:` being ignored by `bluetoothd` for system-connected BLE HID peripherals when the app's own `CBCentralManager` had not yet attached to the peripheral: BlueNap now attaches via `connect(_:options:)` (~0.4ms for an already-connected peripheral) and immediately issues `cancelPeripheralConnection:options:` with `Force = true` and `DoNotAutoConnectBuiltInServices = true` inside `didConnect`.
  - Cleanly releases BlueNap's client reference inside `didConnect` after wake reconnection without disconnecting the system HID link.

## [2.5.1] - 2026-12-06

### Fixed
- **Prevent Immediate BLE HID Reconnection on Sleep (Fixes #1)**:
  - Fixed an issue where BLE HID peripherals (such as BLE mice and voice remotes like RC001) immediately auto-reconnected after `IOBluetoothDevice.closeConnection()`, because macOS `IOBluetooth` invokes `cancelPeripheralConnection:force:` with `DoNotAutoConnectBuiltInServices = NO`.
  - Added CoreBluetooth `CBCentralManager` disconnect integration passing `kCBCancelConnectOptionForce = true` and `kCBCancelConnectOptionDoNotAutoConnectBuiltInServices = true` for connected LE peripherals, preventing `bluetoothd` from auto-reconnecting built-in HID services during sleep.
  - Added non-blocking async `CBCentralManager.connect(_:)` restoration on wake for previously disconnected LE peripherals and added a `0.5s` per-device cooldown to the sleep reconnection guard.

## [2.5.0] - 2026-12-06

### Added & Fixed
- **Bluetooth Remote Control & Selective HID Disconnect Support (Fixes #1)**:
  - Added dedicated `.remote` device classification (recognizing remotes such as Xiaomi Bluetooth Voice Remote RC001 and `kBluetoothDeviceClassMinorPeripheral2RemoteControl`) so remote controls appear in the selective disconnect list without disabling Bluetooth globally.
  - Added an explicit **"Allow disconnecting HID / input devices"** toggle in Bluetooth Preferences (`allowDisconnectingInputDevices`) with a clear `HID` badge and wake-safety warning, enabling users to force-disconnect specific HID peripherals on sleep while keeping mice, keyboards, and trackpads protected by default.
  - Added an event-driven sleep-time Bluetooth reconnection guard (`IOBluetoothDevice.register(forConnectNotifications:)`) that immediately disconnects targeted devices if they attempt to auto-reconnect during system sleep or maintenance wakes, preventing unintended Mac wakeups at 0.0% idle CPU.
  - Prevented synchronous `openConnection()` wake stalls for `.remote` and `.input` devices since HID peripherals reconnect naturally on user input.
  - Normalized Bluetooth MAC address matching across `-` and `:` formats.
- **Automated Three-Platform Release Script (`release.sh`)**:
  - Added `./release.sh` to automate `swiftlint --strict`, Universal `bluenap-wifid` + Release `.app` builds, `BlueNap.dmg` & `BlueNap.app.zip` packaging, `bluenap.rb` SHA256 sync, and publishing across GitHub (Repo + Release), Gitee (Mirror + `downloads/BlueNap.app.zip`), and Homebrew Tap (`jorchford/homebrew-bluenap`).

## [2.4.0] - 2026-11-13

### Fixed & Optimized
- **Deep Memory & CPU Optimization (Resident Footprint reduced to ~12MB, 0.0% CPU)**:
  - **Zero Shared Asset Mappings**: Eliminated automatic system mappings of `CoreGlyphs.bundle/Assets.car` (111.8MB), `CoreGlyphsPrivate` (23.7MB), `CoreNLP/tokruleLE.data`, and `tokenizer/zh/Hans/*.dic` dictionaries by decoding the status bar template icon directly in memory from raw PNG byte streams (`StatusBarIconRenderer`).
  - **On-Demand Menu Construction**: Completely replaced `MainMenu.xib` pre-allocation with dynamic on-demand `NSMenu` construction (`AppDelegate+MenuBuilder.swift`), eliminating idle `NSMenuItem` heap allocations until the menu is actually opened.
  - **CoreGraphics Status Badges**: Replaced paired Bluetooth device vector SF Symbols with lightweight custom CoreGraphics status indicators, preventing CoreUI vector glyph cache retention and heap fragmentation.
  - **Multi-Zone Darwin Malloc Reclamation**: Executed multi-pass `malloc_zone_pressure_relief` sweeps across all Darwin heap zones upon settings window close and background transitions, cutting dirty resident footprint from 35.5 MB down to ~12 MB (a 65% reduction).
  - **AutoWiFi Zero-Subprocess Event Engine**: Converted network manual/DHCP detection in `bluenap-wifid` to direct in-memory `SCDynamicStore` queries, added a 1.0s cancellable serial debounce queue for network flapping, and built with `-Osize` symbol-stripped binaries for true 0.0% CPU idling.

### Changed
- **A+ Swift 6 Code Quality**:
  - Full compliance with Swift 6 complete concurrency (`SWIFT_STRICT_CONCURRENCY = complete`).
  - Zero warnings and zero errors under strict `swiftlint` rules across all 32 source files.
  - Version bump to 2.4 across App, DMG, Homebrew cask, and documentation.

## [2.1.1] - 2026-10-24

### Fixed
- **Memory Optimization (Physical Footprint reduced from ~61MB to ~12MB)**:
  - Completely eliminated all CLI subprocess spawning (`networksetup`, `ioreg`, `route`, `pgrep`, `launchctl print`) from `WiFiNetworkMonitor` and `WiFiDaemonManager`.
  - Converted network gateway, DNS, manual/DHCP configuration, and process status checks to 100% in-memory queries via `SCDynamicStoreCopyValue` and Darwin `proc_listallpids`/`proc_name`.
  - Automatically halt network monitoring and reclaim memory resources when the settings window closes.
- **Resolved Xcode Hang Risk & QoS Priority Inversion**:
  - Removed synchronous AppleScript executions during routine configuration changes; user configurations are saved instantly in Application Support (`~/Library/Application Support/BlueNap/bluenap-wifi.conf`).
  - Isolated privileged service installations to background utility queues with asynchronous continuations.

### Changed
- **Official App Branding & Multilingual App Name Support**:
  - Configured `LSHasLocalizedDisplayName` and `CFBundleLocalizations` in `Info.plist` to enable macOS LaunchServices and Finder to natively display **蓝憩** in Simplified Chinese, **藍憩** in Traditional Chinese, and **BlueNap** in English and Japanese.
  - Dynamically set `ProcessInfo.processInfo.processName` at application launch to reflect the localized app name in Activity Monitor, Force Quit, and system dialogs.
  - Set `PRODUCT_NAME` and `CFBundleDisplayName` to **BlueNap** (Chinese: **蓝憩**).
  - Added full multi-language localizations: Traditional Chinese (`zh-Hant`) and Japanese (`ja`), alongside Simplified Chinese (`zh-Hans`) and English (`en`).
  - Implemented runtime menu item localization so menu bars dynamically match the system language.

## [2.1.0] - 2026-10-24

### Added
- **AutoWiFi Intelligent Static IP Auto-Switching Subsystem**:
  - Automatically detects connected Wi-Fi SSID and applies tailored static IPv4 configurations (IP address, subnet mask, router, DNS servers).
  - Automatically restores DHCP when disconnecting from configured SSIDs or joining untracked networks.
  - Global master toggle for static IP auto-binding (`isAutoWiFiBindingEnabled`) and per-profile toggles (`isEnabled`).
  - Native LaunchDaemon (`bluenap-wifid`) written in Swift to replace the legacy 700-line shell script, maintaining 0.0% CPU and zero polling via `SCDynamicStoreCreate` kernel notifications.
  - Full daemon service lifecycle management inside the Settings UI: Install, Start, Stop, Restart, and Uninstall `/Library/LaunchDaemons/com.red.bluenap.autowifi.plist`.
  - Live network status card displaying current SSID, IPv4, Subnet, Router, DNS, and manual/DHCP status with "Apply Rule Now" button.
  - Profile edit sheet with "Use Current Wi-Fi" one-click autofill, live IPv4 format validation, and one-tap domestic & international DNS presets (AliDNS, DNSPod, 114DNS, Cloudflare, Google).
  - Compatible with `/usr/local/etc/bluenap-wifi.conf` and legacy `/usr/local/etc/wifi-static-ip-switcher.conf` INI formats.
- **Preferences & UI Upgrades**:
  - Expanded Preferences window frame to 580x540 for comfortable layout.
  - Added dedicated screenshot generation option (`--screenshot`) with Retina export.

## [2.0.1] - 2026-10-21

### Fixed
- Fixed Bluetooth device selection reactivity where `@ObservationIgnored` cache prevented SwiftUI view re-renders when toggling devices.
- Resolved mutual exclusivity deadlock between full Bluetooth toggle and per-device disconnect toggles.
- Fixed Swift 6 actor-isolation warning on `screenIsUnlocked` distributed notification closure via `MainActor.assumeIsolated`.
- Fixed memory ballooning when hiding the menu bar icon by aggressively unbinding `NSAlert` modal windows, status items, dynamic menus, and invoking `malloc_zone_pressure_relief`.
- Lazily released SwiftUI `NSHostingView` and `NSWindow` on settings window close to reclaim memory.

### Added
- Linked developer official website (https://app.needai.top/app/bluenap) and Tactile (妙触) app recommendations in About tab and README.

## [2.0.0] - 2026-10-20

### Added
- Complete rewrite with Swift 6 and strict concurrency checking (`SWIFT_STRICT_CONCURRENCY = complete`).
- Dedicated native SwiftUI Liquid Glass Preferences window with tabs: Bluetooth, Wi-Fi, General, and About.
- Full Chinese (Simplified, `zh-Hans`) localization support across menus, status bar tooltips, alerts, accessibility, and preferences.
- Smart paired Bluetooth device identification with SF Symbols (headphones, watch, mouse, keyboard, controller, audio).
- Headless / background-only daemon mode with failsafe relaunch detection to re-open settings.
- Missing `NSBluetoothAlwaysUsageDescription` and `NSBluetoothPeripheralUsageDescription` in Info.plist for macOS Sonoma/Sequoia TCC compliance.
- True lazy-loading of window controllers and hosting views to reduce idle memory usage to the bare minimum.
- VoiceOver accessibility labels and hints for menu bar and settings items.

### Fixed
- Fixed Swift 6 actor-isolation compiler warnings on `NSAnimationContext.runAnimationGroup` completion handlers and `@objc @MainActor` notification selectors.
- Fixed WindowServer/HIToolbox menu tracking deadlock caused by asynchronous tasks inside `menuWillOpen`.
- Filtered HID input devices (mice, keyboards, trackpads) to eliminate IOBluetooth BLE packet drop issues.

### Changed
- Converted hardware controllers into actor-isolated services (`BluetoothService`, `WiFiService`).
- State management modernized to `@Observable` and `@MainActor` (`AppState`, `Preferences`).
- Upgraded minimum macOS deployment target to macOS 14.0 (Sonoma).

### Removed
- Third-party `LaunchAtLogin` SPM dependency and legacy framework bindings.
- Legacy `BluetoothManager.swift` and `WiFiManager.swift`.

## [March 2023]

### Added
- Option to disconnect Bluetooth devices on sleep.

### Fixed
- Bluetooth devices could remain disconnected after a quick sleep/wake cycle.
- Bluetooth no longer fails to reconnect after unlocking the screen when the wake action is set to enable.

## [December 2022]

### Added
- Wi-Fi support: optionally disable Wi-Fi on sleep and re-enable on wake.
- Website menu item with the version number shown as a tooltip.

### Changed
- State is now restored when the screen is unlocked instead of on power up.

## [October 2022]

### Added
- Alert with instructions for showing the menu bar icon again after hiding it.
- Tooltip on the menu bar icon.

## [September 2022]

### Added
- Status bar icon is re-added when the app is launched a second time.
- Settings sync when the menu is opened, so manual edits via the `defaults` utility are picked up.

### Changed
- Lowered the minimum macOS version to 10.12.

## [August 2022]

### Added
- Wake behavior options: remember previous state, always enable, or never enable Bluetooth.
- Cmd+Q keyboard shortcut for the Quit menu item.

## [March 2022]

### Added
- Bluetooth state is remembered before sleep and restored on wake.

## [February 2021]

### Added
- Headless mode that hides the menu bar icon.
- Bluetooth is turned on when the app launches, and turned off during shutdown.

## [December 2020]

### Changed
- Updated the Homebrew cask install command for Homebrew 2.7.

## [July 2020]

### Added
- Homebrew installation instructions in the README.

## [June 2020]

### Added
- Installation instructions in the README.

## [April 2020]

### Added
- Initial release.
- Disable Bluetooth on sleep and re-enable on wake.

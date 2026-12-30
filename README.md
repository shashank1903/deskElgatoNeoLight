# DeskLight: a smarter Elgato Key Light for macOS

A small, local-first Hammerspoon controller for a Wi-Fi-enabled Elgato Key Light. Built for a Key Light Neo behind a monitor; the shared script makes brightness, color temperature and hardware preferences configurable.

## What it does

- Turns the lights off when the Mac or its displays sleep, and on when the display wakes—even at the locked login screen—with bounded network retries.
- Switches to configurable daylight-white lighting (6000K by default) only while a camera is in use; restores the scheduled or manually selected profile after a five-second release grace period. Switching between apps (including Teams, Zoom and code editors) never changes the lighting.
- Schedules morning, work, evening, night, late-night and weekend color temperatures; includes manually selected focus and late-night lighting modes.
- Adds the **Desk** macOS menu bar controller and optional keyboard shortcuts.
- Offers optional display, charger, inactivity, Wi-Fi and device-identity restrictions; periodic state correction maintains the configured brightness.
- Supports opt-in Open-Meteo cloud cover/sunset integration and local focus/reminder timers.
- Optional Nanoleaf Shapes integration: follows the shared desk power policy, switches off when a camera is detected, then resumes with the current Elgato white color temperature after the camera stops.

## Setup

1. Install [Hammerspoon](https://www.hammerspoon.org/) and ensure your Key Light is reachable on your trusted local network. Find the IPv4 address in Elgato Control Center's device settings; a DHCP reservation is recommended. Do not forward port 9123 to the internet.
2. Download `desk-light.lua`. Set `IP` in its settings block to your light's private IPv4 address. Customize brightness and Kelvin values as desired.
3. Save it to `~/.hammerspoon/desk-light.lua`. Back up your existing `init.lua`, remove any previous automation targeting the same light, then add:

   ```lua
   dofile(hs.configdir .. "/desk-light.lua")
   ```

4. Reload Hammerspoon. Open the **Desk > Automation** menu to configure optional features. For device verification, first enter your light's serial number; for weather, enter approximate city coordinates and enable the weather setting. Weather uses [Open-Meteo](https://open-meteo.com/); no weather request is made until enabled. Camera detection does not record video and no calendar access is needed.

## Wake and lock behavior

By default, a visible lock screen does not prevent the lights from turning on. The display sleep and system sleep events turn them off; a display wake restores the current profile without waiting for the password or Touch ID. Select **Desk > Automation > Keep lights off until unlocked** to restore the old lock-gated behavior. Hardware/network restrictions and independent manual-off preferences still apply. Hammerspoon must already be running in a logged-in macOS session; it cannot run at the initial FileVault or pre-login screen after a full shutdown.

## Automatic lighting schedule

Default temperatures use the Mac’s local clock (weekend and opt-in weather profiles can override the daytime schedule):

| Local time | Color temperature |
| --- | ---: |
| 6 AM–9 AM | 5000K |
| 9 AM–5 PM | 5500K |
| 5 PM–8 PM | 4500K |
| 8 PM–10 PM | 3500K |
| 10 PM–6 AM | 3000K |

The late-night setting (`LATE_NIGHT_K`) applies automatically at 10 PM and continues until 6 AM. Select **Desk > Late night** to apply it manually at any time. Select **Automatic schedule** (Ctrl + Option + A) to resume time-based changes. Manual presets and camera override behavior remain unchanged; during camera use, Elgato uses its meeting temperature and Shapes turn off.

## Optional Nanoleaf Shapes

1. Set `NANOLEAF_IP` to the panels' reserved private IPv4 address in the Lua settings block. Leave it blank if you do not use Shapes.
2. Reload Hammerspoon. Open **Desk > Pair Nanoleaf Shapes…**.
3. Hold the physical Shapes controller power button for 5–7 seconds until its indicator flashes, then click **Pair** within 30 seconds. The script stores the returned API token in local Hammerspoon settings, scoped to the device IP. Do not share those settings or expose port 16021 to the internet; the local API uses unencrypted HTTP.
4. Test by opening and closing a camera app. Shapes follow the common desk power policy on wake and sleep (including the awake lock screen by default), except that actual camera activity overrides Shapes to OFF. Camera-property events and a one-second polling fallback detect activity; response also depends on device/network latency. After the camera stops, a five-second grace period prevents flicker before Shapes resume at the current synchronized white temperature. If camera detection errors, the panels remain off. Elgato retains its meeting profile and flashes independently when focus sessions finish.

By default, `NANOLEAF_SYNC_TEMPERATURE = true` sends the same target Kelvin value to Shapes whenever the desk-light profile changes (automatic schedule, weather or manual adjustments). Both lights use a maximum of 6500K while Shapes is paired and temperature sync is active. The Elgato API rounds to integer mired values, so the reported Kelvin values may differ slightly; actual perceived colors may also differ by hardware. Shapes brightness is unchanged. Temperature synchronization uses static white mode and overrides any active colored/animated Nanoleaf scene. Set `NANOLEAF_SYNC_TEMPERATURE = false` to retain the earlier power-only behavior and preserve scenes instead. The desired state is reasserted approximately every 30 seconds to recover from external app changes.

**Independent power:** Select **Desk > Turn Elgato Key Light off** or **Turn Nanoleaf Shapes off** to switch off only that light. Both manual-off preferences persist across lock/unlock, sleep/wake and Hammerspoon reloads. The corresponding **on (automatic)** action restores that light’s own automation without changing the other. Both still obey sleep, optional lock gating and configured hardware/network restrictions; Shapes also remain off while the camera is active or camera detection is unavailable. Temperature profiles continue to be shared, even if only one light is enabled. Focus-timer flashes only affect Elgato when it is enabled.

The **Desk** menu shows pairing, temperature and command status; use the pairing action again if authorization is rejected. No cloud login or calendar access is used by the Shapes integration. Use only on a trusted LAN.

## Focus timer

Open **Desk > Focus timer** and select 25 minutes, 50 minutes, or **Custom duration…** to enter any whole-minute duration from 1 to 10,080 (seven days). The macOS menu bar shows the remaining time (for example, `☀ Desk · 24:59`) and updates every second. Starting another timer replaces the existing one; invalid input or cancelling the dialog leaves it unchanged.

When the timer expires, the countdown disappears, a break alert appears, and the light flashes five times (five off/on cycles, each phase held for at least one second after the device acknowledges it). The final on-state restores the normal temperature and configured brightness (100% by default). The flash signal is skipped or stopped when the normal rules require the light to be off, or while a camera/meeting mode is active. A network failure may interrupt the signal; the controller restores its normal policy after a 90-second timeout. **Cancel focus timer** also stops an active flash sequence.

The timer uses elapsed wall-clock time, so time spent asleep counts toward the session; an expired alert appears when the Mac is active again. Reloading Hammerspoon resets the countdown.

## Shortcuts

| Ctrl + Option + … | Action |
| --- | --- |
| L | Toggle Elgato power |
| S | Toggle Nanoleaf Shapes power (when configured and paired) |
| M | Meeting mode |
| F | Focus |
| N | Night |
| A | Automatic schedule |
| Left / Right | Warmer / cooler |

Registered shortcuts are displayed next to their corresponding Desk menu items (⌃ = Control, ⌥ = Option); temperature adjustments are shown in the Temperature submenu. Set `HOTKEYS = false` if these conflict with your setup; shortcut labels then disappear.

## Notes

- Developed from a working Key Light Neo configuration; the generalized version needs validation on your own hardware and Hammerspoon version. Other Elgato light models may expose different controls or limits.
- Automatic meeting lighting is triggered by actual camera activity rather than the foreground application, calendar events or audio-only calls. Select Meeting / daylight manually if you want cool white without a camera. The previous foreground-detection setting is no longer used, even if it was enabled in an older installation. Manual OFF and optional hardware restrictions take precedence.
- The serial check prevents accidentally controlling a different device reporting a different serial at the same private IP; it is not cryptographic authentication. Wi-Fi restrictions and identity checks are alternative options. On a laptop, consider one of them to reduce misdirected requests while travelling.
- After a display disconnect or system sleep, switching the light off is only possible while the Mac still has network connectivity. Check the Hammerspoon console for connectivity errors.
- Troubleshooting: confirm the reserved IP in Control Center, allow local-network access if prompted, and use **Desk > Retry / reapply settings**.

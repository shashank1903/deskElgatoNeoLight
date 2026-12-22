# DeskLight: a smarter Elgato Key Light for macOS

A small, local-first Hammerspoon controller for a Wi-Fi-enabled Elgato Key Light. Built for a Key Light Neo behind a monitor; the shared script makes brightness, color temperature and hardware preferences configurable.

## What it does

- Turns the light off on lock/sleep and on upon unlock/wake, with bounded network retries.
- Switches to configurable daylight-white lighting (6000K by default) while a camera is in use, or when a supported meeting app is in the foreground; restores the automatic profile afterwards.
- Schedules morning, work, evening, night and weekend color temperatures; includes coding and manual focus modes.
- Adds the **Desk** macOS menu bar controller and optional keyboard shortcuts.
- Offers optional display, charger, inactivity, Wi-Fi and device-identity restrictions; periodic state correction maintains the configured brightness.
- Supports opt-in Open-Meteo cloud cover/sunset integration and local focus/reminder timers.

## Setup

1. Install [Hammerspoon](https://www.hammerspoon.org/) and ensure your Key Light is reachable on your trusted local network. Find the IPv4 address in Elgato Control Center's device settings; a DHCP reservation is recommended. Do not forward port 9123 to the internet.
2. Download `desk-light.lua`. Set `IP` in its settings block to your light's private IPv4 address. Customize brightness and Kelvin values as desired.
3. Save it to `~/.hammerspoon/desk-light.lua`. Back up your existing `init.lua`, remove any previous automation targeting the same light, then add:

   ```lua
   dofile(hs.configdir .. "/desk-light.lua")
   ```

4. Reload Hammerspoon. Open the **Desk > Automation** menu to configure optional features. For device verification, first enter your light's serial number; for weather, enter approximate city coordinates and enable the weather setting. Weather uses [Open-Meteo](https://open-meteo.com/); no weather request is made until enabled. Camera detection does not record video and no calendar access is needed.

## Focus timer

Open **Desk > Focus timer** and select 25 or 50 minutes. The macOS menu bar shows the remaining time (for example, `☀ Desk · 24:59`) and updates every second. When the timer expires, the countdown disappears and the existing break alert appears. Select **Cancel focus timer** to remove it immediately. The timer uses elapsed wall-clock time, so time spent asleep counts toward the session; an expired alert appears when the Mac is active again. Reloading Hammerspoon resets the countdown.

## Shortcuts

| Ctrl + Option + … | Action |
| --- | --- |
| L | Toggle power |
| M | Meeting mode |
| F | Focus |
| N | Night |
| A | Automatic schedule |
| Left / Right | Warmer / cooler |

Set `HOTKEYS = false` if these conflict with your setup.

## Notes

- Developed from a working Key Light Neo configuration; the generalized version needs validation on your own hardware and Hammerspoon version. Other Elgato light models may expose different controls or limits.
- Meeting-app detection is based on the foreground application, not calendar events or a guaranteed live-meeting signal; the camera state is checked separately. Manual OFF and optional hardware restrictions take precedence.
- The serial check prevents accidentally controlling a different device reporting a different serial at the same private IP; it is not cryptographic authentication. Wi-Fi restrictions and identity checks are alternative options. On a laptop, consider one of them to reduce misdirected requests while travelling.
- After a display disconnect or system sleep, switching the light off is only possible while the Mac still has network connectivity. Check the Hammerspoon console for connectivity errors.
- Troubleshooting: confirm the reserved IP in Control Center, allow local-network access if prompted, and use **Desk > Retry / reapply settings**.

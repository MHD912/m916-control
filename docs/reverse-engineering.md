# M916-PRO-4K protocol notes

The reference release is the Redragon M916-PRO-4K 2986-G1 Windows installer dated 2023-11-29, version 1.0.0.4. Its SHA-256 is `17c697f7b7f1fbfed00e02f992456ed2dcac58f9894b346ad26b9b5c496ff673`. The installer’s configuration, managed assembly, and native HID library were analyzed with Reverse Engineer Anything and checked against the live device where available.

## Connection and reports

| Connection | USB ID | Supported polling rates |
| --- | --- | --- |
| USB cable | `3554:F54D` | 125, 250, 500, 1000 Hz |
| Standard receiver | `3554:F54C` | 125, 250, 500, 1000 Hz |
| 4K receiver | `3554:F54F` | 125, 250, 500, 1000, 2000, 4000 Hz |

The Windows driver uses `mi_01&col05`. On the tested 4K receiver, that collection has usage page `FF02`, usage `02`, and report ID `08`. Its service advertises primary usage `FF05:00`, so the macOS transport examines the report descriptor. Reports are 17 bytes including the report ID and hold up to ten payload bytes. The complete report sums to `0x55` modulo 256.

The identity request `01` sends four random bytes followed by four zero bytes. The first two identity fields at report offsets 10–11 are company ID `17` and model ID `06`. Profile operations require both fields to match. Receiver pairing remains available before a compatible mouse is online.

| Command | Purpose |
| --- | --- |
| `02` | Driver activity |
| `03`, `04` | Wireless presence and battery status |
| `05`, `06` | Start pairing by company ID and poll the result |
| `07`, `08`, `09` | Write settings, read settings, and restore defaults |
| `0E`, `0F` | Read and select the active profile |
| `12`, `B3` | Mouse and 4K receiver-controller firmware versions |
| `14`, `15` | Write and read the 4K receiver’s indicator-mode register |
| `16`, `17` | Set and read wireless long-range mode |

Pairing stores the company ID after the two declared payload bytes. The app waits on status `01`, completes on `02`, and surfaces failure on `03`. Stopping the wait ends host polling. Reset requires an acknowledgment before applying the shipped wireless default for long range. The 4K receiver accepts indicator-mode commands, but the tested receiver has no physical indicator for them. The app reads that register for backup metadata. Receiver USB and controller versions are separate fields.

## Settings layout

Each of the four profiles contains 6,912 bytes. Fixed and variable records carry additive checksums. Settings transactions verify the original bytes, write and read back the changed records, and roll back verified changes if an operation fails. After a transport interruption, rollback can reconnect to the same USB registry device and confirm the original profile before restoring remaining changes. This preserves bytes that have since changed elsewhere.

The PAW3395 configuration supports five stages from 50 to 26,000 DPI in steps of 50. The 8-bit X/Y codes use extension bits above 12,800 DPI. The sensor shows Corded mode over USB and at the higher wireless polling rates. This display rule leaves the stored wireless power preference intact. The peak-performance enable and duration are at `0xB5` and `0xB7`. The shipped options hide the separate lighting sleep record at `0xAD`.

The five editable button slots include Back and Forward in slots four and five of the profile. The Windows editor retains old shortcut and macro records when a button is remapped. Assigning a macro copies its events to the button’s slot, and the assignment stores its repeat mode. Windows protects the last Left Click mapping.

## Windows files and macro behavior

A Windows `.bin` profile has a 64-byte header identifying `Compx Inc` and `3395`, followed by a 10,428-byte packed settings structure. The text macro format uses the `Compx Inc ` signature, a name, an action count, a repeat value, and a six-byte hex record per action. The hex parser supports compact and spaced records. Windows exports uppercase hex and CRLF line endings.

Repeat values `253`, `254`, and `255` mean until the same button is pressed again, until release, and until any key is pressed, respectively. Fixed repeats run from 1 through 250. A delay is stored on the preceding action. Each inserted mouse click consists of a press and release. The installed English and Chinese resources expose keyboard actions, clicks and delay insertion. Existing X/Y records and files with the `Compx Inc Move-XY` signature can still be read and exported.

The Windows tray opens or hides the controls and saves the library before exit. On macOS the menu-bar icon exposes the equivalent open and quit actions. The Windows surface calibration screen uses a timed interaction. The reachable installed UI did not invoke the native device-calibration wrapper.

## Verification

- The wired and 4K connections passed backed-up settings write and readback tests on Apple silicon. The native app also verified four profile selections, wireless range settings, pairing, and a factory reset followed by restoration on the 4K receiver. Indicator-mode verification covered register readback.
- Keyboard shortcut and macro events were captured from the physical 4K-connected mouse. The receiver reported ordinary pointer motion, but emitted no pointer reports during playback of a mixed keyboard and X/Y macro.
- Automated tests cover the standard receiver, settings rollback and cancellation, profile and macro file interchange, report framing, device identity checks, and invalid or interrupted transactions.

# GG Store — Attendance (Absensi)

How staff clock in and out in GG Store Cashier, how the system stops the two usual ways of cheating (**fake GPS** and **"titip absen"**, where a colleague clocks in for someone who is not there), what managers and the owner see, and what is still missing.

Screen and menu names are written exactly as they appear in the apps (Indonesian), e.g. **Absensi**, **Kehadiran**, **Perlu dicek**.

> Status as of 29 November 2026: phase 1 is implemented. The server side is covered by `API/test/integration/attendance.test.js` (11 scenarios, every anti-cheat check). The back-office pages and the app's manager screens, kiosk QR and PIN pad were checked in a browser. **The camera, the face check, real GPS and the mock-location flag have not been tried on a phone yet**: there is no Android SDK on the development machine. See [Testing on a real device](#10-testing-on-a-real-device).

---

## Contents

1. [Overview](#1-overview)
2. [How cheating is stopped](#2-how-cheating-is-stopped)
3. [The checks and what they lead to](#3-the-checks-and-what-they-lead-to)
4. [Roles and permissions](#4-roles-and-permissions)
5. [Setting it up (first time)](#5-setting-it-up-first-time)
6. [Flutter app: views and usage](#6-flutter-app-views-and-usage)
7. [Web back office: views and usage](#7-web-back-office-views-and-usage)
8. [Shift lock](#8-shift-lock)
9. [Privacy and data kept](#9-privacy-and-data-kept)
10. [Testing on a real device](#10-testing-on-a-real-device)
11. [Where the code lives](#11-where-the-code-lives)
12. [Unfinished and ideas for phase 2](#12-unfinished-and-ideas-for-phase-2)

---

## 1. Overview

There are two ways to clock in at a store:

| Way | Who | What the employee does |
| --- | --- | --- |
| **Own phone** (*HP pribadi*) | Staff who carry their phone | Open **Absensi** in the app → **Absen Masuk** → selfie with a head turn → the app takes several GPS fixes → scan the QR on the store's tablet → done. |
| **Store tablet** (*kios*) | Staff without a phone, or as a backup | On the tablet in kiosk mode: tap your name → enter your 6-digit PIN → selfie → done. |

The **server decides** whether a clock-in counts, and the **server's clock** is the time recorded: the phone's clock is only compared with it. Every clock-in ends up in one of four states:

| Status | Label | Counts as present? | Meaning |
| --- | --- | --- | --- |
| `accepted` | Diterima | yes | Every check passed. |
| `flagged` | Perlu dicek | yes, until a manager rejects it | Something was doubtful (weak GPS, phone clock off, face check could not run). A manager approves or rejects it. |
| `rejected` | Ditolak | no | A hard check failed (fake GPS, outside the store, no or wrong QR). The attempt is **kept** as a trail. |
| `void` | Dibatalkan | no | A manager cancelled it with a reason (e.g. clocked in by mistake). |

Attendance is **off by default** for every location. The owner turns it on per location (see [section 5](#5-setting-it-up-first-time)); until then nothing changes for anyone, shifts included.

## 2. How cheating is stopped

No single check stops a determined cheater, so each clock-in carries several independent proofs and the server weighs them.

**Fake GPS** (mock location apps, emulators, replayed coordinates):

- The app reads Android's **mock-location flag** on every fix (`Position.isMocked`). Any mocked fix → **rejected**.
- The app sends **3–4 fresh fixes** about a second apart. Real GPS wobbles a little; fake GPS apps often repeat the exact same point → flagged *Koordinat GPS sama persis*.
- Fixes older than 2 minutes → flagged (*Data GPS sudah lama*). Accuracy worse than 50 m → flagged.
- The best fix must lie inside the store's **radius** (default 100 m; a little of the reported accuracy, at most 25 m, is forgiven at the edge). Outside → **rejected**.
- On a phone, the employee must also **scan the store tablet's QR**, which changes every 30 seconds and is signed with a per-location secret. Faking a location does not help without standing in front of the tablet. No QR or a wrong / expired / other-store QR → **rejected**.

**"Titip absen"** (someone else clocks in for you):

- **One phone per employee, one employee per phone.** A phone must be registered and **approved by a manager**; approving a new phone revokes the old one. Logging in with a colleague's account on your phone does not work: the phone is bound to its owner.
- **Selfie with a liveness check**: one photo looking straight, one with the head turned left or right (chosen at random). A printed photo or a picture on another screen cannot turn its head. Photos come from the camera only, never the gallery. The straight photo is kept for the manager to see.
- On the kiosk, the **PIN** is personal (bcrypt-hashed; 5 wrong tries lock it for 15 minutes) and a **selfie** is taken too, so a colleague who knows the PIN still shows their own face.
- **Separation of duties**: managers cannot approve their own phone, review or void their own clock-ins, or enter manual attendance for themselves.

**Replays and tampering**: each clock-in needs a **one-time challenge** from the server (valid 2 minutes, used once), so a captured request cannot be sent again. The phone's clock is only compared with the server's: off by more than 2 minutes → flagged.

## 3. The checks and what they lead to

Hard flags reject the clock-in; soft flags send it to **Perlu dicek**. The risk score (0–100) is the sum of the weights and helps managers sort.

| Code | Label in the apps | Effect | Weight |
| --- | --- | --- | --- |
| `mock_location` | Lokasi palsu (fake GPS) terdeteksi | rejected | 100 |
| `outside_geofence` | Di luar area lokasi | rejected | 100 |
| `no_location` | Lokasi GPS tidak dikirim | rejected (phone) | 100 |
| `qr_missing` | Belum memindai QR di tablet toko | rejected (phone, when QR is required) | 100 |
| `qr_invalid` | QR tidak valid, kedaluwarsa, atau dari lokasi lain | rejected | 100 |
| `liveness_failed` | Pemeriksaan wajah hidup gagal | flagged | 50 |
| `kiosk_outside` | Tablet kios berada di luar area lokasi | flagged | 50 |
| `static_location` | Koordinat GPS sama persis di semua sampel | flagged | 35 |
| `stale_location` | Data GPS sudah lama, bukan lokasi saat ini | flagged | 30 |
| `liveness_unverified` | Pemeriksaan wajah hidup tidak berjalan di perangkat ini | flagged | 30 |
| `clock_skew` | Jam di HP berbeda jauh dari server | flagged | 25 |
| `low_accuracy` | Akurasi GPS rendah | flagged | 20 |
| `few_samples` | Sampel GPS terlalu sedikit | flagged (phone) | 10 |
| `manual` | Dicatat manual oleh manajer | information only | 0 |

Other rules enforced by the server (answered with an error, nothing stored):

- Clock in while already clocked in, or clock out without clocking in → refused, with the time and place of the open clock-in.
- Clock out at a different location than the clock-in → refused ("absen pulang di sana").
- A selfie is required when the location requires one; files must be JPEG or PNG, at most 4 MB.

The thresholds live at the top of `API/src/services/attendance.js` (QR window 30 s, challenge 120 s, clock skew 120 s, low accuracy 50 m, stale GPS 120 s, selfie retention 90 days, PIN 5 tries / 15 minutes).

## 4. Roles and permissions

| Permission | Given to | Allows |
| --- | --- | --- |
| `attendance.clock` | branch manager, cashier, warehouse staff | Clock in and out, register own phone, set own kiosk PIN. |
| `attendance.view_location` | branch manager, accountant | The board (**Kehadiran**), the review list (read), the monthly recap, selfies. |
| `attendance.manage` | branch manager | Approve / revoke phones, set up the kiosk, approve / reject flagged clock-ins, void, manual entries, reset PINs. |
| `settings.manage` | owner | Location settings: on/off, coordinates, radius, which proofs are required, shift lock, new QR secret. |

The owner has every permission at every location. Permissions are per location, like everything else: a branch manager of BR01 manages BR01's staff and kiosk only. Branch managers cannot change their own store's radius or turn checks off; only the owner can.

## 5. Setting it up (first time)

1. **Owner — set the store's location** (web: **Absensi → Lokasi Absensi**). Stand inside the store and press **Pakai lokasi saya sekarang**, or paste coordinates from Google Maps (**Lihat di Google Maps** checks them). Keep the radius small (100 m is the default; 30–2000 m allowed). Choose the required proofs (selfie, QR for phones) and whether cashiers must clock in before opening a shift. Tick **Aktifkan absensi di lokasi ini**.
2. **Branch manager — set up the kiosk tablet** (app on the store's tablet: **Absensi → Jadikan tablet ini kios** → pick the branch). Then **Buka mode kios**. The tablet stays signed in as the manager and shows the rotating QR plus the staff list. Put it where staff pass when they arrive.
3. **Each employee — register their phone** (app: **Absensi → Daftarkan HP ini**). The manager approves it in **Absensi → Perangkat** (app) or **Absensi → Perangkat** (web), ideally with the employee standing in front of them.
4. **Each employee — set a kiosk PIN** (app: **Absensi → PIN absensi kios**, current password required). Needed only to clock in on the tablet.

From then on: arrive → **Absen Masuk**; leave → **Absen Pulang**.

## 6. Flutter app: views and usage

Entry points: the **Absensi** quick action on **Home**, and **Pengaturan → Karyawan → Absensi**. Both appear for anyone with an attendance permission.

### 6.1 Absensi (employee)

- **Today's card**: "Belum absen masuk hari ini" / "Sedang bekerja di BR01 sejak 08.15" / "Sudah absen pulang hari ini", a location choice when the employee works at several stores, the big **Absen Masuk** / **Absen Pulang** button, and what the location requires (QR, selfie, radius).
- **HP ini**: not registered → **Daftarkan HP ini**; waiting for approval; revoked (with the reason); or ready. The button is disabled until the phone is approved.
- **PIN absensi kios**: set or change the 6-digit PIN.
- **Hari ini**: today's clock-ins with their status; tap one to see the details and the reasons.
- On a kiosk tablet the page says so instead of offering phone registration.

### 6.2 Clocking in from the phone

**Absen Masuk** opens a checklist that runs step by step: *Selfie dan cek wajah* → *Mengambil lokasi GPS* → *Memindai QR di tablet toko* → *Mengirim ke server*. The order keeps every proof fresh: the QR, valid for about a minute, comes last. If a step fails, **Coba lagi** resumes from that step; a failed send also retakes GPS and the QR. The result screen shows **Diterima**, **Perlu dicek** ("manajer akan memeriksanya") or **Ditolak** with the reasons.

The selfie screen asks for a straight photo, then a head turn to the left or right. After three failed tries it offers **Kirim tanpa lolos cek**: the clock-in goes through as *Perlu dicek* for the manager.

### 6.3 Kiosk mode (store tablet)

Full screen, dark: a large clock, the **rotating QR** (renews every 30 s, countdown shown) and the staff of the location ("Tidak bawa HP? Ketuk nama Anda…"). Each name shows *Ketuk untuk absen masuk*, *Sedang bekerja · ketuk untuk pulang*, *Absen di BR02* (clocked in elsewhere), or *Belum punya PIN*. Tapping a name opens the PIN pad, then the selfie; the result is shown for 5 seconds. The tablet's own GPS is sent when available (a tablet moved out of the store gets flagged). **Keluar** asks for confirmation.

### 6.4 Manager screens

- **Kehadiran hari ini**: per location and day (arrows or a date picker): counts (*Bekerja*, *Pulang*, *Belum absen*, *Perlu dicek*) and one row per employee with first in, last out, hours, pending and rejected counts, *manual*, *belum punya PIN*. Tap a person for their day: every clock-in, **Catat absen manual**, **Reset PIN kios**. The **Absen manual** button records a clock-in or clock-out for someone who could not (at most 7 days back, reason required).
- **Perlu dicek**: flagged clock-ins (approve / reject) and, on the second tab, rejected attempts (the trail), last 30 days, per location or all.
- **Perangkat**: phones waiting for approval, active phones and kiosks (**Cabut** with a reason), recently revoked ones.
- **Clock-in details** (from any list): the selfie, server time, location, way (phone / kiosk / manual and the device), distance and GPS accuracy, QR, face check, risk score, each check's result, notes, who reviewed or voided it. Managers see **Setujui** / **Tolak** for flagged ones and **Batalkan absen** for counted ones, never for their own.

## 7. Web back office: views and usage

The **Absensi** group in the sidebar (before Pengaturan):

| Page | Path | For | What it shows |
| --- | --- | --- | --- |
| Kehadiran | `/attendance` | view_location | The day's board per location and date, with **Absen manual** (manage). Click a person for their day. |
| Perlu Dicek | `/attendance/review` | view_location | Flagged, rejected or all clock-ins since a date, with the selfie thumbnail, flags and risk score. Click a row for the details dialog (approve, reject, void). |
| Rekap Absensi | `/attendance/recap` | view_location | Per month: days present, total hours, flagged days, pending, rejected and manual counts per employee; click for the days. **CSV** export. |
| Perangkat Absensi | `/attendance/devices` | manage | Phones and kiosks filtered by status; approve, reject, revoke. |
| Lokasi Absensi | `/attendance/sites` | everyone with attendance access (owner edits) | Per location: coordinates (**Pakai lokasi saya sekarang**, **Lihat di Google Maps**), radius, required proofs, shift lock, kiosk count and last seen, **Buat ulang kunci QR** (invalidates the QR shown on the kiosks until they refresh). |

## 8. Shift lock

When a location has **Shift kasir hanya bisa dibuka oleh yang sudah absen masuk** on, a cashier must be clocked in **at that location** before opening a cash shift; otherwise opening is refused ("Absen masuk dulu sebelum membuka shift kasir di lokasi ini."). Automatic shift opening (smart shifts) skips cashiers who have not clocked in. With attendance off, or the option off, shifts work exactly as before.

## 9. Privacy and data kept

- Selfies are stored **privately** on the API server (`API/uploads/absensi/YYYY/MM/<id>.jpg`, not under the public uploads path) and served only to the employee and to people with `attendance.view_location` at that location.
- Selfies are **deleted after 90 days** (a job runs at start-up and every 6 hours); the clock-in record stays and shows "Foto dihapus (90 hari)". This keeps the photos for disputes without holding biometric data longer than needed (UU PDP).
- The face check runs **on the device**; only its result (passed / failed / could not run, the head angles) is sent, never a face template.
- Every clock-in keeps the GPS fixes, distance, accuracy, IP and user agent; reviews, voids, manual entries, device approvals and PIN changes are written to the audit log.
- Tell staff what is collected and why before turning attendance on.

## 10. Testing on a real device

What could not be tested on the development machine (no Android SDK, the browser blocks the camera):

- The **camera** and the **two-pose face check** (Google ML Kit; Android and iOS only, on web and desktop the photo is sent unchecked and flagged *liveness_unverified*).
- **Real GPS fixes** and the **mock-location flag**: install any "Fake GPS" app on a test phone, enable it as the mock location app in Developer options, and try to clock in: it must be rejected.
- **Scanning the kiosk QR** with the phone camera.

A test round on a branch with attendance on: register a phone and approve it from another manager account; clock in normally (accepted); with fake GPS (rejected); from outside the radius (rejected); without scanning (rejected); with the phone clock moved 10 minutes (flagged); clock out; on the kiosk with the right and a wrong PIN; then check the board, the review list and the recap on the web.

Build notes:

- **Android**: camera and location permissions were already in the manifest; minSdk 26 is enough for ML Kit.
- **iOS**: ML Kit needs **iOS 15.5 or newer**; the deployment target was raised from 12.0 to 15.5. When `ios/Podfile` is generated, set `platform :ios, '15.5'` in it.

## 11. Where the code lives

| Part | Files |
| --- | --- |
| Database | `API/migrations/20261129000000_attendance.js` (`attendance_sites`, `attendance_devices`, `attendance_challenges`, `attendance_events`, the three permissions); the kiosk PIN uses the existing `users.pin_hash` |
| Checks and helpers | `API/src/services/attendance.js` (flags, geofence, rotating QR, evaluation, shift lock, selfie storage and clean-up, PIN lockout) |
| API | `API/src/routes/attendance.js` (`/api/attendance/*`, listed on `/api/docs`); shift lock hooks in `API/src/routes/cash_sessions.js` and `API/src/services/shifts.js` |
| Tests | `API/test/integration/attendance.test.js`; `app/test/attendance_models_test.dart` with fixtures in `app/test/fixtures/attendance/` |
| Web | `web/src/pages/attendance/AttendancePages.tsx`, types in `web/src/api/types.ts` |
| App | `app/lib/core/models/attendance.dart`, `app/lib/core/services/attendance_service.dart`, `app/lib/features/attendance/` (GPS sampler, face check, selfie, clock-in flow, kiosk, manager pages) |

## 12. Unfinished and ideas for phase 2

Not in phase 1:

- **Schedules and lateness**: there are no shift schedules yet, so the recap has hours and days present but no *terlambat* / *pulang cepat* or overtime.
- **Offline clock-in**: clocking in needs a connection (the server must issue the challenge and check the QR). A queued offline clock-in would be easy to fake.
- **Root / jailbreak and emulator detection** (Play Integrity / App Attest): not checked yet; the mock flag, GPS sampling and the QR cover most fake-GPS apps, but a rooted phone with a hooked location provider could hide the mock flag. The QR still requires being at the tablet.
- **Face matching**: the liveness check proves a live face, not *whose* face. A manager compares the selfie with the person. Matching against an enrolled reference photo would catch a colleague with a known PIN on the kiosk automatically.
- **Payroll export** beyond the recap CSV, leave and sick days, and notifications to managers when something waits for review.
- The kiosk keeps the manager signed in; a dedicated kiosk login (and keeping the screen awake) would be safer for unattended tablets.

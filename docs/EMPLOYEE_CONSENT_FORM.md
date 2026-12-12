# Zion Employee Device Usage & Privacy Agreement

**Purpose:** Verification of business outbound calls conducted via personal SIM devices.  
**Applicability:** All calling agents and sales representatives utilizing personal Android devices for Zion lead outreach.

---

## 1. Background & Purpose

Zion utilizes a native Android application ("Zion Call Tracker") to verify outbound business cold calls made by employees from their personal SIM cards. This eliminates the need for expensive third-party bridge telephony providers while ensuring verified work productivity.

---

## 2. Guaranteed Privacy Safeguards & Data Lifecycle

Zion explicitly warrants and agrees to the following technical and operational privacy protections:

1. **On-Device Memory Filtering:**
   - To match an outbound work call to an assigned lead, Android architecture requires the application to query recent outgoing call log entries within the active dial window into volatile device memory.
   - The application checks each entry's dialed number against the assigned lead's E.164 phone number.
   - Any unrelated or personal call records queried into memory are immediately discarded on-device. They are **NEVER saved to persistent device storage, NEVER logged to disk, and NEVER transmitted or uploaded to Zion servers**.
2. **Absolute Non-Retention of Personal Data:**
   - Personal incoming calls, personal outgoing calls, contacts, SMS messages, WhatsApp communications, photos, and browser history are strictly non-retained. The application requests only the minimum necessary telephony permissions for outgoing verification.
3. **Work Call Recordings (when switched on by Zion):**
   - The application never records, intercepts or listens to calls itself. Android does not allow it, and the app contains no recording code.
   - Many phones' own dialers can record calls automatically. When Zion has call recording switched on, and after the employee submits the post-call dialog for a connected call to an assigned lead placed through the app, the application looks for the dialer's recording of **that one call** and uploads it to Zion's private storage.
   - The application only considers audio files saved in a call-recording folder within minutes of that call, and only uses one whose file name contains the lead's number or whose length matches the call. It never uploads a file whose name contains any other number, and it never reads WhatsApp/Telegram voice notes, music or other audio. Recordings of personal calls are never uploaded.
   - Reading the dialer's recordings needs the "Music and audio" (Android 13+) or "Storage" permission. It can be refused or revoked in the phone's settings; calls still work, the recording is simply not uploaded and the employee is told so.
   - Only Zion owners can listen to recordings, through the admin portal. Each playback is logged with who listened and when. Employees can see whether each of their calls has a recording.
   - **Customer notice:** while recording is on, the app reminds the employee during every call to tell the customer that the call is recorded for quality and training. Employees must give this notice at the start of each call.
4. **Data Verification Scope (What is Uploaded):**
   - Only work calls placed to assigned leads are recorded upon post-call dialog submission:
     1. Outgoing phone number (matching assigned lead).
     2. Call initiation timestamp.
     3. Duration of the call in seconds (evaluated against the ≥10-second connected threshold).
     4. SIM slot identifier (if reported by the Android OS).
     5. Verification evidence source (`device_log` vs `manual`).
5. **On-Duty Live Location Sharing:**
   - While the employee is clocked in, the application shares the device's GPS location **continuously** with Zion owners/managers, who can see the team's live positions on a map in the admin portal. It also records a location point when the employee clocks in and when they submit the post-call dialog for a call to an assigned lead.
   - Each point stores latitude, longitude, location accuracy, whether the device reported a mock/fake location provider, and a timestamp.
   - **Sharing happens only during a work shift.** It starts at clock-in and **stops the moment the employee clocks out.** Nothing is collected while the employee is off duty.
   - While location is being shared, Android displays a **persistent notification** on the device so the employee can always see that sharing is active. The continuous sharing runs in a foreground service; it does not track the employee silently.
   - Location permission (including "Allow all the time", which Android requires for sharing to continue when the app is in the background during a shift) can be refused or revoked in the phone's settings. If it is, the shift and calls still work; location is simply not shared and the employee is told so.

---

## 3. Data Retention & Departure Protocol

1. **Retention Period:**
   - Device-specific call logs and location check-ins are retained for performance audit purposes for a maximum of 90 days, after which they are archived or scrubbed.
   - Call recordings are deleted automatically after the retention period set by Zion (90 days by default).
2. **Employee Departure:**
   - Upon conclusion of employment or contract with Zion:
     - The employee's account and device binding are immediately deactivated in Supabase.
     - The employee may uninstall the application, which immediately purges all local cache and tokens.
     - Device identifiers associated with the employee are permanently disassociated.

---

## 4. Employee Acknowledgement & Signature

By signing below, I acknowledge that:
1. I have read and understood the terms of this Device Usage & Privacy Agreement.
2. I consent to the installation of the Zion Call Tracker application on my Android device.
3. I understand that only work calls placed to assigned leads will be verified, and my personal calls remain completely private.
4. I consent to my live device location being shared continuously with and visible to Zion managers while I am clocked in, with a notification shown on my phone the whole time, and I understand that sharing starts when I clock in, stops when I clock out, and does not happen at any other time.
5. I consent to my phone's own recordings of calls to assigned leads made through the application being uploaded and listened to by Zion owners while call recording is switched on, and I will tell each customer at the start of the call that it is recorded.

---

**Employee Name:** _____________________________________________  

**Mobile SIM Number:** _________________________________________  

**Signature:** _________________________________________________  

**Date:** _____________________________________________________  

---

**Approved on behalf of Zion:**  

**Manager Name:** _____________________________________________  

**Signature:** _________________________________________________  

**Date:** _____________________________________________________  

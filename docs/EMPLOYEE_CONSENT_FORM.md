# Orvyqmedia Employee Device Usage & Privacy Agreement

**Purpose:** Verification of business outbound calls conducted via personal SIM devices.  
**Applicability:** All calling agents and sales representatives utilizing personal Android devices for Orvyqmedia lead outreach.

---

## 1. Background & Purpose

Orvyqmedia utilizes a native Android application ("Orvyqmedia Caller") to verify outbound business cold calls made by employees from their personal SIM cards. This eliminates the need for expensive third-party bridge telephony providers while ensuring verified work productivity.

---

## 2. Guaranteed Privacy Safeguards & Data Lifecycle

Orvyqmedia explicitly warrants and agrees to the following technical and operational privacy protections:

1. **On-Device Memory Filtering:**
   - To match an outbound work call to an assigned lead, Android architecture requires the application to query recent outgoing call log entries within the active dial window into volatile device memory.
   - The application checks each entry's dialed number against the assigned lead's E.164 phone number.
   - Any unrelated or personal call records queried into memory are immediately discarded on-device. They are **NEVER saved to persistent device storage, NEVER logged to disk, and NEVER transmitted or uploaded to Orvyqmedia servers**.
2. **Absolute Non-Retention of Personal Data:**
   - Personal incoming calls, personal outgoing calls, contacts, SMS messages, WhatsApp communications, photos, and browser history are strictly non-retained. The application requests only the minimum necessary telephony permissions for outgoing verification.
3. **Work Call Recordings (when switched on by Orvyqmedia):**
   - The application never records, intercepts or listens to calls itself. Android does not allow it, and the app contains no recording code.
   - Many phones' own dialers can record calls automatically. When Orvyqmedia has call recording switched on, and after the employee submits the post-call dialog for a connected call to an assigned lead placed through the app, the application looks for the dialer's recording of **that one call** and uploads it to Orvyqmedia's private storage.
   - The application only considers audio files saved in a call-recording folder within minutes of that call, and only uses one whose file name contains the lead's number or whose length matches the call. It never uploads a file whose name contains any other number, and it never reads WhatsApp/Telegram voice notes, music or other audio. Recordings of personal calls are never uploaded.
   - Reading the dialer's recordings needs the "Music and audio" (Android 13+) or "Storage" permission. It can be refused or revoked in the phone's settings; calls still work, the recording is simply not uploaded and the employee is told so.
   - Only Orvyqmedia owners can listen to recordings, through the admin portal. Each playback is logged with who listened and when. Employees can see whether each of their calls has a recording.
   - **Customer notice:** while recording is on, the app reminds the employee during every call to tell the customer that the call is recorded for quality and training. Employees must give this notice at the start of each call.
4. **Data Verification Scope (What is Uploaded):**
   - Only work calls placed to assigned leads are recorded upon post-call dialog submission:
     1. Outgoing phone number (matching assigned lead).
     2. Call initiation timestamp.
     3. Duration of the call in seconds (evaluated against the ≥10-second connected threshold).
     4. SIM slot identifier (if reported by the Android OS).
     5. Verification evidence source (`device_log` vs `manual`).
5. **On-Duty Location Check-ins:**
   - The application records the device's GPS location at exactly two moments, and only while the employee is clocked in:
     1. When the employee clocks in (starts a work shift).
     2. When the employee submits the post-call dialog for a call to an assigned lead.
   - Each check-in stores latitude, longitude, location accuracy, whether the device reported a mock/fake location provider, and a timestamp. It is visible to Orvyqmedia owners/managers in the admin portal, where the most recent check-in per employee is shown on a live map.
   - **There is no continuous, background, or off-duty location tracking.** The app requests foreground location permission only; it cannot read location while closed or while the employee is off duty.
   - Location permission can be refused or revoked in the phone's settings. If it is, the shift and calls still work; the check-in is simply not recorded and the employee is told so.

---

## 3. Data Retention & Departure Protocol

1. **Retention Period:**
   - Device-specific call logs and location check-ins are retained for performance audit purposes for a maximum of 90 days, after which they are archived or scrubbed.
   - Call recordings are deleted automatically after the retention period set by Orvyqmedia (90 days by default).
2. **Employee Departure:**
   - Upon conclusion of employment or contract with Orvyqmedia:
     - The employee's account and device binding are immediately deactivated in Supabase.
     - The employee may uninstall the application, which immediately purges all local cache and tokens.
     - Device identifiers associated with the employee are permanently disassociated.

---

## 4. Employee Acknowledgement & Signature

By signing below, I acknowledge that:
1. I have read and understood the terms of this Device Usage & Privacy Agreement.
2. I consent to the installation of the Orvyqmedia Caller application on my Android device.
3. I understand that only work calls placed to assigned leads will be verified, and my personal calls remain completely private.
4. I consent to my device location being recorded and visible to Orvyqmedia managers when I clock in and when I submit a call, during work shifts only, and I understand it is not tracked at any other time.
5. I consent to my phone's own recordings of calls to assigned leads made through the application being uploaded and listened to by Orvyqmedia owners while call recording is switched on, and I will tell each customer at the start of the call that it is recorded.

---

**Employee Name:** _____________________________________________  

**Mobile SIM Number:** _________________________________________  

**Signature:** _________________________________________________  

**Date:** _____________________________________________________  

---

**Approved on behalf of Orvyqmedia:**  

**Manager Name:** _____________________________________________  

**Signature:** _________________________________________________  

**Date:** _____________________________________________________  
